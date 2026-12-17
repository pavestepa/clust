// Source offsets are bytes; columns count Unicode scalar values.
pub fn continuation(byte: u8): bool {
    return byte >= 128 && byte <= 191;
}

pub fn valid_utf8(bytes: Array<u8>): bool {
    var offset: usize = 0;
    while offset < bytes.len() {
        let first = bytes[offset];
        if first < 128 {
            offset += 1;
            continue;
        }
        var width: usize = 0;
        var low: u8 = 128;
        var high: u8 = 191;
        if first >= 194 && first <= 223 {
            width = 2;
        } else if first >= 224 && first <= 239 {
            width = 3;
            if first == 224 { low = 160; }
            if first == 237 { high = 159; }
        } else if first >= 240 && first <= 244 {
            width = 4;
            if first == 240 { low = 144; }
            if first == 244 { high = 143; }
        } else {
            return false;
        }
        if width > bytes.len() - offset { return false; }
        let second = bytes[offset + 1];
        if second < low || second > high { return false; }
        var index: usize = 2;
        while index < width {
            if !continuation(bytes[offset + index]) { return false; }
            index += 1;
        }
        offset += width;
    }
    return true;
}

[Copy] pub struct Location {
    pub present: bool;
    pub line: usize;
    pub column: usize;
    new(present: bool, line: usize, column: usize) {
        self.present = present;
        self.line = line;
        self.column = column;
    }
}

pub class Source {
    pub id: usize;
    pub name: Array<u8>;
    pub text: Array<u8>;
    pub line_starts: Array<usize>;

    new(id: usize, name: Array<u8>, text: Array<u8>) {
        var starts: Array<usize> = [0];
        var offset: usize = 0;
        while offset < text.len() {
            let byte = text[offset];
            offset += 1;
            if byte == 13 {
                if offset < text.len() && text[offset] == 10 { offset += 1; }
                starts.push(offset);
            } else if byte == 10 {
                starts.push(offset);
            }
        }
        self.id = id;
        self.name = name;
        self.text = text;
        self.line_starts = starts;
    }

    pub fn location(self, offset: usize): Location {
        if offset > self.text.len() {
            return Location.new(false, 0, 0);
        }
        if offset < self.text.len() && continuation(self.text[offset]) {
            return Location.new(false, 0, 0);
        }
        // Equivalent to partition_point(start <= offset), minus one.
        var low: usize = 0;
        var high = self.line_starts.len();
        while low < high {
            let middle = low + (high - low) / 2;
            if self.line_starts[middle] <= offset {
                low = middle + 1;
            } else {
                high = middle;
            }
        }
        let line = low - 1;
        var index = self.line_starts[line];
        var column: usize = 1;
        while index < offset {
            if !continuation(self.text[index]) { column += 1; }
            index += 1;
        }
        return Location.new(true, line + 1, column);
    }
}

// PC01 and the current native target use 64-bit source IDs and offsets.
pub const SOURCE_MAX: usize = 18446744073709551615;
pub const SYNTHETIC_BASE: usize = 9223372036854775807;

fn saturated_add(left: usize, right: usize): usize {
    if right > SOURCE_MAX - left { return SOURCE_MAX; }
    return left + right;
}

[Copy] pub struct Span {
    pub source: usize;
    pub start: usize;
    pub end: usize;
    new(source: usize, start: usize, end: usize) {
        self.source = source;
        self.start = start;
        self.end = end;
    }

    pub fn source_origin(self): Span {
        if self.source >= SYNTHETIC_BASE {
            let start = self.start / 65536;
            return Span.new(self.source - SYNTHETIC_BASE, start, saturated_add(start, 1));
        }
        return Span.new(self.source, self.start, self.end);
    }

    pub fn synthetic(self, role: usize): Span {
        let origin = self.source_origin();
        let base: usize = if origin.start > SOURCE_MAX / 65536 { SOURCE_MAX }
            else { origin.start * 65536 };
        let start = saturated_add(base, role);
        return Span.new(SYNTHETIC_BASE + origin.source, start, saturated_add(start, 1));
    }

    pub fn join(self, other: Span): Span {
        assert(self.source == other.source);
        let start = if self.start < other.start { self.start } else { other.start };
        let end = if self.end > other.end { self.end } else { other.end };
        return Span.new(self.source, start, end);
    }
}

// Decode one scalar of validated UTF-8. Callers advance by the returned width.
[Copy] pub struct Scalar {
    pub code: u32;
    pub width: usize;
    new(code: u32, width: usize) { self.code = code; self.width = width; }
}

pub fn decode(bytes: Array<u8>, offset: usize): Scalar {
    let first = bytes[offset] as u32;
    if first < 128 { return Scalar.new(first, 1); }
    var code: u32 = 0;
    var width: usize = 0;
    if first < 224 { code = first & 31; width = 2; }
    else if first < 240 { code = first & 15; width = 3; }
    else { code = first & 7; width = 4; }
    var index: usize = 1;
    while index < width {
        code = (code << 6) | ((bytes[offset + index] as u32) & 63);
        index += 1;
    }
    return Scalar.new(code, width);
}
