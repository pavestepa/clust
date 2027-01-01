use core.result.Result;
use core.json.Value;
use core.string.String;
use core.bytes.{match_text, append_range};
use core.utf8.{encode, decode_range};

pub const INVALID_TEMPLATE: i32 = -39;
pub const MISSING: i32 = -2;
pub const TOO_LARGE: i32 = -7;
const LITERAL: u8 = 0;
const FIELD: u8 = 1;
const SECTION: u8 = 35;
const INVERSE: u8 = 94;
const CLOSE: u8 = 47;

class Token {
    pub kind: u8
    pub value: String
    new(kind: u8, value: String) { self.kind = kind; self.value = value; }
}

fn part(raw: Array<u8>, first: usize, last: usize): String {
    return match decode_range(raw, first, last) {
        Result.Ok(s) => s,
        Result.Err(_) => { assert(false); return String.new(""); },
    };
}

fn lookup(context: Value, key: String): Result<Value, i32> {
    if key.equals(String.new(".")) { return Result.Ok(context.clone()); }
    let parts = key.split(".");
    var value = context.clone();
    var i: usize = 0;
    while i < parts.len() {
        let next = match value.get(parts.at(i)) {
            Result.Ok(v) => v,
            Result.Err(_) => { return Result.Err(MISSING); },
        };
        value = next;
        i += 1;
    }
    return Result.Ok(value);
}

fn truth(value: Value): bool {
    if value.kind() == core.json.NULL { return false; }
    if value.kind() == core.json.BOOL { return core.result.unwrap_or(value.as_bool(), false); }
    if value.kind() == core.json.STRING { return value.bytes().len() > 2; }
    if value.kind() == core.json.ARRAY {
        let raw = value.bytes();
        return core.json.space(raw, 1) < raw.len() - 1;
    }
    return true;
}

fn append(var out: Array<u8>, data: Array<u8>, html: bool, limit: usize): i32 {
    if data.len() > limit - out.len() { return TOO_LARGE; }
    if !html {
        append_range(out, data, 0, data.len());
        return 0;
    }
    var i: usize = 0;
    while i < data.len() {
        let c = data.at(i);
        var entity = "";
        if c == 38 { entity = "&amp;"; }
        else if c == 60 { entity = "&lt;"; }
        else if c == 62 { entity = "&gt;"; }
        else if c == 34 { entity = "&quot;"; }
        else if c == 39 { entity = "&#39;"; }
        if out.len() == limit || str_byte_len(entity) > limit - out.len() { return TOO_LARGE; }
        if entity == "" { out.push(c + 0); }
        else { core.bytes.push_text(out, entity); }
        i += 1;
    }
    return 0;
}

fn interpolate(var out: Array<u8>, value: Value, html: bool, limit: usize): i32 {
    if value.kind() == core.json.STRING {
        return match value.as_text() {
            Result.Ok(s) => append(out, encode(s), html, limit),
            Result.Err(e) => e,
        };
    }
    return append(out, value.bytes(), html, limit);
}

pub class Template {
    tokens: Array<Token>
    ends: Array<usize>

    new(tokens: Array<Token>, ends: Array<usize>) {
        self.tokens = tokens;
        self.ends = ends;
    }

    render_range(self, var out: Array<u8>, context: Value, first: usize, end: usize, html: bool, limit: usize): i32 {
        var i = first;
        while i < end {
            let ref token = self.tokens.at(i);
            let kind = token.kind + 0;
            if kind == LITERAL {
                let rc = append(out, encode(token.value), false, limit);
                if rc != 0 { return rc; }
                i += 1;
                continue;
            }
            let value = match lookup(context, token.value) {
                Result.Ok(v) => v,
                Result.Err(e) => {
                    if kind == FIELD { return e; }
                    core.json.null_value()
                },
            };
            if kind == FIELD {
                let rc = interpolate(out, value, html, limit);
                if rc != 0 { return rc; }
                i += 1;
                continue;
            }
            let stop = self.ends.at(i) + 0;
            if kind == INVERSE || value.kind() == core.json.BOOL {
                if truth(value) == (kind == SECTION) {
                    let rc = self.render_range(out, context, i + 1, stop, html, limit);
                    if rc != 0 { return rc; }
                }
            } else if value.kind() == core.json.ARRAY {
                let list = match value.items() {
                    Result.Ok(v) => v,
                    Result.Err(e) => { return e; },
                };
                var j: usize = 0;
                while j < list.len() {
                    let rc = self.render_range(out, list.at(j), i + 1, stop, html, limit);
                    if rc != 0 { return rc; }
                    j += 1;
                }
            } else if truth(value) {
                let rc = self.render_range(out, value, i + 1, stop, html, limit);
                if rc != 0 { return rc; }
            }
            i = stop + 1;
        }
        return 0;
    }

    pub render(self, data: Value, html: bool, limit: usize): Result<String, i32> {
        var out: Array<u8> = [];
        let rc = self.render_range(out, data, 0, self.tokens.len(), html, limit);
        if rc != 0 { return Result.Err(rc); }
        return core.utf8.decode(out);
    }
}

pub fn compile(source: String): Result<Template, i32> {
    let raw = encode(source);
    var tokens: Array<Token> = [];
    var ends: Array<usize> = [];
    var stack: Array<usize> = [];
    var i: usize = 0;
    while i < raw.len() {
        let start = i;
        while i < raw.len() && !match_text(raw, i, "{{") { i += 1; }
        if i > start {
            tokens.push(Token.new(LITERAL, part(raw, start, i)));
            ends.push(0);
        }
        if i == raw.len() { break; }
        i += 2;
        let first = i;
        while i < raw.len() && !match_text(raw, i, "}}") { i += 1; }
        if i == raw.len() { return Result.Err(INVALID_TEMPLATE); }
        let tag = part(raw, first, i).trim();
        i += 2;
        if tag.len() == 0 { return Result.Err(INVALID_TEMPLATE); }
        let prefix = tag.at(0) + 0;
        if prefix == 33 { continue; }
        var kind = FIELD;
        var key = tag.clone();
        if prefix == SECTION || prefix == INVERSE || prefix == CLOSE {
            kind = prefix;
            key = part(encode(tag), 1, tag.len()).trim();
            if prefix == CLOSE {
                if stack.len() == 0 { return Result.Err(INVALID_TEMPLATE); }
                let index = stack.at(stack.len() - 1) + 0;
                if !key.equals(tokens.at(index).value) { return Result.Err(INVALID_TEMPLATE); }
                ends[index] = tokens.len();
                stack.pop();
            } else {
                if stack.len() == 64 { return Result.Err(INVALID_TEMPLATE); }
                stack.push(tokens.len());
            }
        }
        if key.len() == 0 || key.contains("{") || key.contains("}") { return Result.Err(INVALID_TEMPLATE); }
        tokens.push(Token.new(kind, key));
        ends.push(0);
    }
    if stack.len() != 0 { return Result.Err(INVALID_TEMPLATE); }
    return Result.Ok(Template.new(tokens, ends));
}
