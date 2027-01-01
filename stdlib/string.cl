use core.vec.{Vec};
use core.option.{Option};

// An owned UTF-8 string. Only validated str and Unicode scalar inputs can
// extend its private byte buffer; read access never grants mutable bytes.
pub class String {
    // Source str values have static storage. Keep that prefix in place and
    // allocate a suffix only when a nonempty append needs writable bytes.
    prefix: str
    suffix: Option<Vec<u8>>

    new(text: str) {
        self.prefix = text;
        self.suffix = Option.None;
    }

    // Native code releases owned byte storage at this lifecycle hook.
    drop() {}

    pub clone(self): String {
        var result = String.new("");
        result.append_string(self);
        return result;
    }

    pub len(self): usize {
        return str_byte_len(self.prefix) + match self.suffix {
            Option.None => 0,
            Option.Some(bytes) => bytes.len(),
        };
    }

    pub is_empty(self): bool { return self.len() == 0; }

    pub byte_at(self, index: usize): u8 {
        let prefix_len = str_byte_len(self.prefix);
        if index < prefix_len { return str_byte_at(self.prefix, index); }
        return match self.suffix {
            Option.Some(bytes) => bytes.at(index - prefix_len) + 0,
            Option.None => { assert(false); 0 },
        };
    }

    pub at(self, index: usize): u8 { return self.byte_at(index); }

    pub clear(var self) {
        self.prefix = "";
        self.suffix = Option.None;
    }

    append_byte(var self, byte: u8) {
        match self.suffix {
            Option.Some(ref var bytes) => { bytes.push(byte); },
            Option.None => {
                var bytes = Vec<u8>.new();
                bytes.push(byte);
                self.suffix = Option.Some(bytes);
            },
        };
    }

    pub append(var self, text: str) {
        var index: usize = 0;
        while index < str_byte_len(text) {
            self.append_byte(str_byte_at(text, index));
            index += 1;
        }
    }

    pub append_string(var self, text: String) {
        var index: usize = 0;
        while index < text.len() {
            self.append_byte(text.byte_at(index));
            index += 1;
        }
    }

    pub push(var self, value: char) {
        let code = value as u32;
        // Finish any fallible growth before writing a multibyte scalar.
        match self.suffix {
            Option.Some(ref var bytes) => {
                let capacity = bytes.len() + 4;
                if capacity > bytes.capacity() {
                    let grown = bytes.capacity() * 2;
                    bytes.reserve(if grown > capacity { grown } else { capacity });
                }
            },
            Option.None => {
                var bytes = Vec<u8>.new();
                bytes.reserve(4);
                self.suffix = Option.Some(bytes);
            },
        };
        if code < 128 {
            self.append_byte(code as u8);
        } else if code < 2048 {
            self.append_byte(((code >> 6) | 192) as u8);
            self.append_byte(((code & 63) | 128) as u8);
        } else if code < 65536 {
            self.append_byte(((code >> 12) | 224) as u8);
            self.append_byte((((code >> 6) & 63) | 128) as u8);
            self.append_byte(((code & 63) | 128) as u8);
        } else {
            self.append_byte(((code >> 18) | 240) as u8);
            self.append_byte((((code >> 12) & 63) | 128) as u8);
            self.append_byte((((code >> 6) & 63) | 128) as u8);
            self.append_byte(((code & 63) | 128) as u8);
        }
    }

    pub char_count(self): usize {
        var count: usize = 0;
        var index: usize = 0;
        while index < self.len() {
            if (self.byte_at(index) & 192) != 128 { count += 1; }
            index += 1;
        }
        return count;
    }

    pub equals(self, other: String): bool {
        if self.len() != other.len() { return false; }
        var index: usize = 0;
        while index < self.len() {
            if self.byte_at(index) != other.byte_at(index) { return false; }
            index += 1;
        }
        return true;
    }

    matches_at(self, start: usize, pattern: str): bool {
        if pattern.len() > self.len() - start { return false; }
        var i: usize = 0;
        while i < pattern.len() {
            if self.at(start + i) != pattern.at(i) { return false; }
            i += 1;
        }
        return true;
    }

    pub starts_with(self, pattern: str): bool { return self.matches_at(0, pattern); }

    pub ends_with(self, pattern: str): bool {
        return pattern.len() <= self.len() && self.matches_at(self.len() - pattern.len(), pattern);
    }

    pub find(self, pattern: str): Option<usize> {
        if pattern.is_empty() { return Option.Some(0); }
        var i: usize = 0;
        while i < self.len() {
            if self.matches_at(i, pattern) { return Option.Some(i); }
            i += 1;
        }
        return Option.None;
    }

    pub contains(self, pattern: str): bool {
        return match self.find(pattern) {
            Option.Some(_) => true,
            Option.None => false,
        };
    }

    // Only called on validated UTF-8 at a scalar boundary. Advance by
    // one scalar even for an empty search pattern.
    next_boundary(self, start: usize): usize {
        var i = start + 1;
        while i < self.len() && (self.at(i) & 192) == 128 { i += 1; }
        return i;
    }

    // The prefix and suffix may use different storage. Decode through
    // byte_at and append whole scalars without exposing a mutable byte view.
    append_range(self, var out: String, start: usize, end: usize) {
        var i = start;
        while i < end {
            let next = self.next_boundary(i);
            let width = next - i;
            var code = self.at(i) as u32;
            if width > 1 {
                if width == 2 { code = code & 31; }
                else if width == 3 { code = code & 15; }
                else { code = code & 7; }
                i += 1;
                while i < next {
                    code = (code << 6) | ((self.at(i) & 63) as u32);
                    i += 1;
                }
            }
            out.push(unicode_scalar_or_replacement(code));
            i = next;
        }
    }

    pub trim(self): String {
        var start: usize = 0;
        var end = self.len();
        while start < end && ascii_space(self.at(start)) { start += 1; }
        while end > start && ascii_space(self.at(end - 1)) { end -= 1; }
        var result = String.new("");
        self.append_range(result, start, end);
        return result;
    }

    pub split(self, separator: str): Vec<String> {
        var parts = Vec<String>.new();
        var start: usize = 0;
        var i: usize = 0;
        let n = self.len();
        while i <= n {
            if self.matches_at(i, separator) {
                var part = String.new("");
                self.append_range(part, start, i);
                parts.push(part);
                start = i + separator.len();
                if !separator.is_empty() { i = start; continue; }
            }
            if i == n { break; }
            i = self.next_boundary(i);
        }
        var last = String.new("");
        self.append_range(last, start, n);
        parts.push(last);
        return parts;
    }

    pub replace(self, pattern: str, replacement: str): String {
        var result = String.new("");
        var start: usize = 0;
        var i: usize = 0;
        let n = self.len();
        while i <= n {
            if self.matches_at(i, pattern) {
                self.append_range(result, start, i);
                result.append(replacement);
                start = i + pattern.len();
                if !pattern.is_empty() { i = start; continue; }
            }
            if i == n { break; }
            i = self.next_boundary(i);
        }
        self.append_range(result, start, n);
        return result;
    }

    pub write(self) {
        var index: usize = 0;
        while index < self.len() {
            write_byte(self.byte_at(index));
            index += 1;
        }
    }
}

fn ascii_space(c: u8): bool { return c == 32 || (c >= 9 && c <= 13); }

// Application strings share the same search and transformation rules.
pub fn find(text: str, pattern: str): Option<usize> { return String.new(text).find(pattern); }
pub fn contains(text: str, pattern: str): bool { return String.new(text).contains(pattern); }
pub fn split(text: str, separator: str): Vec<String> { return String.new(text).split(separator); }
pub fn replace(text: str, pattern: str, replacement: str): String {
    return String.new(text).replace(pattern, replacement);
}

pub fn trim(text: str): str {
    var start: usize = 0;
    var end = text.len();
    while start < end && ascii_space(text.at(start)) { start += 1; }
    while end > start && ascii_space(text.at(end - 1)) { end -= 1; }
    return text.slice(start, end);
}
