use core.result.Result;
use core.string.String;
use core.utf8.{encode, decode_range, terminated};
use core.bytes.append_range;

pub const INVALID_PATTERN: i32 = -36;
pub const NO_MATCH: i32 = -2;

extern "C" {
    fn clust_std_regex_new_v1(pattern: Array<u8>, ignore_case: i32): u64;
    fn clust_std_regex_ref_v1(id: u64, retain: i32);
    fn clust_std_regex_find_v1(id: u64, data: Array<u8>, start: usize, var out: Array<u8>): i32;
}

class Pattern {
    pub id: u64
    new(id: u64) { self.id = id; }
    pub clone(self): Pattern {
        unsafe* { clust_std_regex_ref_v1(self.id, 1); }
        return Pattern.new(self.id);
    }
    drop() { unsafe* { clust_std_regex_ref_v1(self.id, 0); } }
}

fn offset(data: Array<u8>, i: usize): usize {
    return (data.at(i) as usize) + (data.at(i + 1) as usize) * 256 +
        (data.at(i + 2) as usize) * 65536 + (data.at(i + 3) as usize) * 16777216;
}

pub class Match {
    pub start: usize
    pub end: usize
    captures: Array<String>
    present: Array<bool>

    new(start: usize, end: usize, captures: Array<String>, present: Array<bool>) {
        self.start = start;
        self.end = end;
        self.captures = captures;
        self.present = present;
    }

    pub len(self): usize { return self.captures.len(); }
    pub group(self, index: usize): Result<String, i32> {
        if index >= self.len() { return Result.Err(-1); }
        if !self.present.at(index) { return Result.Err(NO_MATCH); }
        return Result.Ok(self.captures.at(index).clone());
    }
}

fn next_start(data: Array<u8>, found: Match): usize {
    if found.end > found.start { return found.end; }
    var i = found.end + 1;
    while i < data.len() && data.at(i) >= 128 && data.at(i) < 192 { i += 1; }
    return i;
}

pub class Regex {
    pattern: Pattern
    new(pattern: Pattern) { self.pattern = pattern; }

    search(self, data: Array<u8>, start: usize): Result<Match, i32> {
        var ranges = core.io.buffer(264);
        var count: i32 = 0;
        unsafe* { count = clust_std_regex_find_v1(self.pattern.id, data, start, ranges); }
        if count < 0 { return Result.Err(count); }
        if count == 0 { return Result.Err(NO_MATCH); }
        var captures: Array<String> = [];
        var present: Array<bool> = [];
        var i: usize = 0;
        while i < (count as usize) {
            let first = offset(ranges, i * 8);
            let last = offset(ranges, i * 8 + 4);
            present.push(first != 4294967295);
            if first == 4294967295 { captures.push(String.new("")); }
            else {
                match decode_range(data, first, last) {
                    Result.Ok(s) => { captures.push(s); },
                    Result.Err(e) => { return Result.Err(e); },
                };
            }
            i += 1;
        }
        return Result.Ok(Match.new(offset(ranges, 0), offset(ranges, 4), captures, present));
    }

    pub find(self, input: String, start: usize): Result<Match, i32> {
        let data = encode(input);
        return self.search(data, start);
    }

    pub matches(self, input: String): bool { return core.result.is_ok(self.find(input, 0)); }

    pub find_all(self, input: String): Result<Array<Match>, i32> {
        let data = encode(input);
        var cursor: usize = 0;
        var found: Array<Match> = [];
        while cursor <= data.len() {
            match self.search(data, cursor) {
                Result.Err(e) => { if e == NO_MATCH { break; } return Result.Err(e); },
                Result.Ok(item) => {
                    cursor = next_start(data, item);
                    found.push(item);
                },
            };
        }
        return Result.Ok(found);
    }

    // Expand $0 through $9. A doubled dollar sign is literal.
    pub replace_all(self, input: String, replacement: String): Result<String, i32> {
        let data = encode(input);
        var out: Array<u8> = [];
        var cursor: usize = 0;
        var first: usize = 0;
        while cursor <= data.len() {
            let item = match self.search(data, cursor) {
                Result.Ok(value) => value,
                Result.Err(e) => { if e == NO_MATCH { break; } return Result.Err(e); },
            };
            append_range(out, data, first, item.start - first);
            var i: usize = 0;
            while i < replacement.len() {
                let b = replacement.at(i);
                if b != 36 { out.push(b + 0); }
                else {
                    i += 1;
                    if i == replacement.len() { return Result.Err(-1); }
                    let c = replacement.at(i);
                    if c == 36 { out.push(36); }
                    else if c >= 48 && c <= 57 {
                        match item.group((c - 48) as usize) {
                            Result.Ok(group) => {
                                let part = encode(group);
                                append_range(out, part, 0, part.len());
                            },
                            Result.Err(e) => { if e != NO_MATCH { return Result.Err(e); } },
                        };
                    } else { return Result.Err(-1); }
                }
                i += 1;
            }
            first = item.end;
            cursor = next_start(data, item);
        }
        append_range(out, data, first, data.len() - first);
        return core.utf8.decode(out);
    }
}

pub fn compile_case(pattern: String, ignore_case: bool): Result<Regex, i32> {
    let source = terminated(pattern);
    unsafe* {
        let id = clust_std_regex_new_v1(source, if ignore_case { 1 } else { 0 });
        if id == 0 { return Result.Err(INVALID_PATTERN); }
        return Result.Ok(Regex.new(Pattern.new(id)));
    }
}

pub fn compile(pattern: String): Result<Regex, i32> { return compile_case(pattern, false); }
