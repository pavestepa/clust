pub fn space(data: Array<u8>, start: usize): usize {
    var i = start;
    while i < data.len() {
        let c = data.at(i) + 0;
        if c != 32 && c != 9 && c != 10 && c != 13 { return i; }
        i += 1;
    }
    return i;
}

// Return the first byte after a JSON string or zero on invalid input.
// Keep escapes in the source so a validated token can be emitted verbatim.
fn hex4(data: Array<u8>, start: usize): usize {
    if start + 4 > data.len() { return 65536; }
    var n: usize = 0;
    var i = start;
    while i < start + 4 {
        let c = data.at(i) as usize;
        n = n * 16;
        if c >= 48 && c <= 57 { n += c - 48; }
        else if c >= 65 && c <= 70 { n += c - 55; }
        else if c >= 97 && c <= 102 { n += c - 87; }
        else { return 65536; }
        i += 1;
    }
    return n;
}

pub fn string_end(data: Array<u8>, start: usize): usize {
    if start >= data.len() || data.at(start) != 34 { return 0; }
    var i = start + 1;
    while i < data.len() {
        let c = data.at(i) + 0;
        i += 1;
        if c == 34 { return i; }
        if c < 32 { return 0; }
        if c == 92 {
            if i == data.len() { return 0; }
            let e = data.at(i) + 0;
            i += 1;
            if e == 117 {
                let code = hex4(data, i);
                if code > 65535 || (code >= 56320 && code <= 57343) { return 0; }
                i += 4;
                if code >= 55296 && code <= 56319 {
                    if i + 6 > data.len() || data.at(i) != 92 || data.at(i + 1) != 117 { return 0; }
                    let low = hex4(data, i + 2);
                    if low < 56320 || low > 57343 { return 0; }
                    i += 6;
                }
            } else if e != 34 && e != 47 && e != 92 && e != 98 && e != 102 && e != 110 && e != 114 && e != 116 { return 0; }
        } else if c >= 128 {
            if c < 194 || c > 244 || i == data.len() { return 0; }
            let first = data.at(i) + 0;
            if (c == 224 && first < 160) || (c == 237 && first > 159) || (c == 240 && first < 144) || (c == 244 && first > 143) { return 0; }
            var count: usize = 1;
            if c >= 224 { count = 2; }
            if c >= 240 { count = 3; }
            while count > 0 {
                if i == data.len() || data.at(i) < 128 || data.at(i) > 191 { return 0; }
                i += 1;
                count -= 1;
            }
        }
    }
    return 0;
}

// A single-member object with a literal ASCII key. Zero denotes failure.
pub fn member(data: Array<u8>, key: str): usize {
    let start = space(data, 0);
    if start >= data.len() || data.at(start) != 123 { return 0; }
    let quote = space(data, start + 1);
    let end = string_end(data, quote);
    if end == 0 || end - quote != str_byte_len(key) + 2 { return 0; }
    var j: usize = 0;
    while j < str_byte_len(key) {
        if data.at(quote + 1 + j) != str_byte_at(key, j) { return 0; }
        j += 1;
    }
    let colon = space(data, end);
    if colon >= data.len() || data.at(colon) != 58 { return 0; }
    return space(data, colon + 1);
}

pub fn object_end(data: Array<u8>, after: usize): bool {
    let i = space(data, after);
    return i < data.len() && data.at(i) == 125 && space(data, i + 1) == data.len();
}

use core.bytes.{append_range, push_text, match_text};
use core.result.Result;
use core.string.String;

pub const INVALID_JSON: i32 = -26;
pub const WRONG_TYPE: i32 = -27;
pub const NOT_FOUND: i32 = -2;
pub const NULL: i32 = 0;
pub const BOOL: i32 = 1;
pub const NUMBER: i32 = 2;
pub const STRING: i32 = 3;
pub const ARRAY: i32 = 4;
pub const OBJECT: i32 = 5;
const MAX_DEPTH: usize = 128;

fn digit(data: Array<u8>, i: usize): bool {
    return i < data.len() && data.at(i) >= 48 && data.at(i) <= 57;
}

fn number_end(data: Array<u8>, start: usize): usize {
    var i = start;
    if i < data.len() && data.at(i) == 45 { i += 1; }
    if !digit(data, i) { return 0; }
    if data.at(i) == 48 { i += 1; }
    else { while digit(data, i) { i += 1; } }
    if i < data.len() && data.at(i) == 46 {
        i += 1;
        if !digit(data, i) { return 0; }
        while digit(data, i) { i += 1; }
    }
    if i < data.len() && (data.at(i) == 101 || data.at(i) == 69) {
        i += 1;
        if i < data.len() && (data.at(i) == 43 || data.at(i) == 45) { i += 1; }
        if !digit(data, i) { return 0; }
        while digit(data, i) { i += 1; }
    }
    return i;
}

// Validate every child, including fields that a later projection may skip.
fn scan(data: Array<u8>, start: usize, depth: usize): usize {
    if start >= data.len() { return 0; }
    let c = data.at(start);
    if c == 34 { return string_end(data, start); }
    if c == 110 && match_text(data, start, "null") { return start + 4; }
    if c == 116 && match_text(data, start, "true") { return start + 4; }
    if c == 102 && match_text(data, start, "false") { return start + 5; }
    if c != 91 && c != 123 { return number_end(data, start); }
    if depth >= MAX_DEPTH { return 0; }
    let close: u8 = if c == 91 { 93 } else { 125 };
    var i = space(data, start + 1);
    if i < data.len() && data.at(i) == close { return i + 1; }
    while i < data.len() {
        if c == 123 {
            let end = string_end(data, i);
            if end == 0 { return 0; }
            i = space(data, end);
            if i >= data.len() || data.at(i) != 58 { return 0; }
            i = space(data, i + 1);
        }
        let next = scan(data, i, depth + 1);
        if next == 0 { return 0; }
        i = space(data, next);
        if i >= data.len() { return 0; }
        if data.at(i) == close { return i + 1; }
        if data.at(i) != 44 { return 0; }
        i = space(data, i + 1);
    }
    return 0;
}

// This helper receives a validated token, including the surrounding quotes.
fn unquote(data: Array<u8>, start: usize, end: usize): String {
    var out = String.new("");
    var i = start + 1;
    while i < end - 1 {
        if data.at(i) != 92 {
            let first = i;
            while i < end - 1 && data.at(i) != 92 { i += 1; }
            match core.utf8.decode_range(data, first, i) {
                Result.Ok(part) => { out.append_string(part); },
                Result.Err(_) => { assert(false); },
            };
        } else {
            var code = data.at(i + 1) as usize;
            i += 2;
            if code == 117 {
                code = hex4(data, i);
                i += 4;
                if code >= 55296 && code <= 56319 {
                    code = 65536 + (code - 55296) * 1024 + (hex4(data, i + 2) - 56320);
                    i += 6;
                }
            } else if code == 110 { code = 10; }
            else if code == 114 { code = 13; }
            else if code == 116 { code = 9; }
            else if code == 98 { code = 8; }
            else if code == 102 { code = 12; }
            out.push(unicode_scalar_or_replacement(code as u32));
        }
    }
    return out;
}

fn quote(var out: Array<u8>, value: String) {
    out.push(34);
    var i: usize = 0;
    while i < value.len() {
        let c = value.at(i);
        if c < 32 {
            push_text(out, "\\u00");
            out.push(str_byte_at("0123456789abcdef", (c / 16) as usize));
            out.push(str_byte_at("0123456789abcdef", (c % 16) as usize));
        } else {
            if c == 34 || c == 92 { out.push(92); }
            out.push(c + 0);
        }
        i += 1;
    }
    out.push(34);
}

// A validated slice has independent ownership. Numbers retain their exact
// spelling and never pass through an intermediate floating-point value.
class Token {
    pub data: Array<u8>
    new(data: Array<u8>) { self.data = data; }
}

fn slice(data: Array<u8>, start: usize, end: usize): Value {
    var raw: Array<u8> = [];
    append_range(raw, data, start, end - start);
    return Value.new(Token.new(raw));
}

pub class Value {
    token: Token
    new(token: Token) { self.token = token; }

    pub kind(self): i32 {
        let c = self.token.data.at(0);
        if c == 110 { return NULL; }
        if c == 116 || c == 102 { return BOOL; }
        if c == 34 { return STRING; }
        if c == 91 { return ARRAY; }
        if c == 123 { return OBJECT; }
        return NUMBER;
    }

    pub bytes(self): Array<u8> { return self.token.data.clone(); }

    pub as_text(self): Result<String, i32> {
        if self.kind() != STRING { return Result.Err(WRONG_TYPE); }
        return Result.Ok(unquote(self.token.data, 0, self.token.data.len()));
    }

    pub as_bool(self): Result<bool, i32> {
        if self.kind() != BOOL { return Result.Err(WRONG_TYPE); }
        return Result.Ok(self.token.data.at(0) == 116);
    }

    pub as_number(self): Result<String, i32> {
        if self.kind() != NUMBER { return Result.Err(WRONG_TYPE); }
        return core.utf8.decode(self.token.data);
    }

    pub as_i64(self): Result<i64, i32> {
        if self.kind() != NUMBER { return Result.Err(WRONG_TYPE); }
        let negative = self.token.data.at(0) == 45;
        let limit: u64 = if negative { 9223372036854775808 } else { 9223372036854775807 };
        var i: usize = if negative { 1 } else { 0 };
        var value: u64 = 0;
        while i < self.token.data.len() {
            if !digit(self.token.data, i) { return Result.Err(WRONG_TYPE); }
            let d = (self.token.data.at(i) - 48) as u64;
            if value > (limit - d) / 10 { return Result.Err(-7); }
            value = value * 10 + d;
            i += 1;
        }
        if value == 9223372036854775808 { return Result.Ok(-9223372036854775807 - 1); }
        if negative { return Result.Ok(0 - (value as i64)); }
        return Result.Ok(value as i64);
    }

    pub get(self, key: String): Result<Value, i32> {
        if self.kind() != OBJECT { return Result.Err(WRONG_TYPE); }
        let ref data = self.token.data;
        var i = space(data, 1);
        var found: usize = 0;
        var stop: usize = 0;
        while i < data.len() - 1 {
            let end = string_end(data, i);
            let name = unquote(data, i, end);
            let start = space(data, space(data, end) + 1);
            let next = scan(data, start, 1);
            if key.equals(name) { found = start; stop = next; }
            i = space(data, space(data, next) + 1);
        }
        if found == 0 { return Result.Err(NOT_FOUND); }
        return Result.Ok(slice(data, found, stop));
    }

    pub keys(self): Result<Array<String>, i32> {
        if self.kind() != OBJECT { return Result.Err(WRONG_TYPE); }
        let ref data = self.token.data;
        var keys: Array<String> = [];
        var i = space(data, 1);
        while i < data.len() - 1 {
            let end = string_end(data, i);
            keys.push(unquote(data, i, end));
            let start = space(data, space(data, end) + 1);
            i = space(data, space(data, scan(data, start, 1)) + 1);
        }
        return Result.Ok(keys);
    }

    pub items(self): Result<Array<Value>, i32> {
        if self.kind() != ARRAY { return Result.Err(WRONG_TYPE); }
        let ref data = self.token.data;
        var items: Array<Value> = [];
        var i = space(data, 1);
        while i < data.len() - 1 {
            let end = scan(data, i, 1);
            items.push(slice(data, i, end));
            i = space(data, space(data, end) + 1);
        }
        return Result.Ok(items);
    }

    // Reject a child that would exceed the decoder's nesting limit before
    // changing the parent. Existing fields keep their insertion order.
    pub put(var self, key: String, value: Value): Result<(), i32> {
        if self.kind() != OBJECT { return Result.Err(WRONG_TYPE); }
        if scan(value.token.data, 0, 1) == 0 { return Result.Err(INVALID_JSON); }
        self.token.data.pop();
        if space(self.token.data, 1) < self.token.data.len() { self.token.data.push(44); }
        quote(self.token.data, key);
        self.token.data.push(58);
        append_range(self.token.data, value.token.data, 0, value.token.data.len());
        self.token.data.push(125);
        return Result.Ok(());
    }

    pub push(var self, value: Value): Result<(), i32> {
        if self.kind() != ARRAY { return Result.Err(WRONG_TYPE); }
        if scan(value.token.data, 0, 1) == 0 { return Result.Err(INVALID_JSON); }
        self.token.data.pop();
        if space(self.token.data, 1) < self.token.data.len() { self.token.data.push(44); }
        append_range(self.token.data, value.token.data, 0, value.token.data.len());
        self.token.data.push(93);
        return Result.Ok(());
    }
}

pub fn decode(data: Array<u8>): Result<Value, i32> {
    let start = space(data, 0);
    let end = scan(data, start, 0);
    if end == 0 || space(data, end) != data.len() { return Result.Err(INVALID_JSON); }
    return Result.Ok(slice(data, start, end));
}

pub fn encode(value: Value): Array<u8> { return value.bytes(); }

fn literal(word: str): Value {
    var data: Array<u8> = [];
    push_text(data, word);
    return Value.new(Token.new(data));
}

pub fn object(): Value { return literal("{}"); }
pub fn array(): Value { return literal("[]"); }
pub fn null_value(): Value { return literal("null"); }
pub fn boolean(value: bool): Value { return if value { literal("true") } else { literal("false") }; }
pub fn integer(value: i64): Value { return literal(core.strconv.format_i64(value)); }

pub fn number(value: String): Result<Value, i32> {
    let data = core.utf8.encode(value);
    if data.len() == 0 || number_end(data, 0) != data.len() { return Result.Err(INVALID_JSON); }
    return Result.Ok(Value.new(Token.new(data)));
}

pub fn text(value: String): Value {
    var data: Array<u8> = [];
    quote(data, value);
    return Value.new(Token.new(data));
}
