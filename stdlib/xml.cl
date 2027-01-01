use core.result.Result;
use core.string.String;
use core.bytes.{push_text, scan_byte};
use core.utf8.{decode_range, decode};

pub const INVALID_XML: i32 = -38;
pub const START: u8 = 1;
pub const END: u8 = 2;
pub const TEXT: u8 = 3;

extern "C" fn clust_std_xml_v1(data: Array<u8>, var out: Array<u8>): i64;

fn valid_name(name: String): bool {
    if name.len() == 0 { return false; }
    var i: usize = 0;
    while i < name.len() {
        let c = name.at(i);
        let letter = (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c == 58 || c >= 128;
        if !letter && (i == 0 || !((c >= 48 && c <= 57) || c == 45 || c == 46)) { return false; }
        i += 1;
    }
    return true;
}

fn escape(var out: Array<u8>, s: String, attribute: bool) {
    var i: usize = 0;
    while i < s.len() {
        let c = s.at(i);
        if c == 38 { push_text(out, "&amp;"); }
        else if c == 60 { push_text(out, "&lt;"); }
        else if c == 62 { push_text(out, "&gt;"); }
        else if c == 34 && attribute { push_text(out, "&quot;"); }
        else if c == 10 && attribute { push_text(out, "&#10;"); }
        else if c == 9 && attribute { push_text(out, "&#9;"); }
        else if c == 13 { push_text(out, "&#13;"); }
        else { out.push(c + 0); }
        i += 1;
    }
}

pub class Event {
    pub kind: u8
    pub value: String
    names: Array<String>
    values: Array<String>

    new(kind: u8, value: String) {
        self.kind = kind;
        self.value = value;
        let names: Array<String> = [];
        let values: Array<String> = [];
        self.names = names;
        self.values = values;
    }

    pub len(self): usize { return self.names.len(); }
    pub name(self, index: usize): String { return self.names.at(index).clone(); }

    pub attribute(self, key: String): Result<String, i32> {
        var i: usize = 0;
        while i < self.names.len() {
            if self.names.at(i).equals(key) { return Result.Ok(self.values.at(i).clone()); }
            i += 1;
        }
        return Result.Err(-2);
    }

    pub add(var self, key: String, value: String): Result<(), i32> {
        if self.kind != START || !valid_name(key) || core.result.is_ok(self.attribute(key)) {
            return Result.Err(INVALID_XML);
        }
        self.names.push(key);
        self.values.push(value);
        return Result.Ok(());
    }

    pub write(self, var out: Array<u8>): Result<(), i32> {
        if self.kind == TEXT { escape(out, self.value, false); return Result.Ok(()); }
        if (self.kind != START && self.kind != END) || !valid_name(self.value) { return Result.Err(INVALID_XML); }
        out.push(60);
        if self.kind == END { out.push(47); }
        escape(out, self.value, false);
        var i: usize = 0;
        while i < self.names.len() {
            out.push(32);
            escape(out, self.names.at(i), false);
            push_text(out, "=\"");
            escape(out, self.values.at(i), true);
            out.push(34);
            i += 1;
        }
        out.push(62);
        return Result.Ok(());
    }
}

fn word(raw: Array<u8>, start: usize, end: usize): String {
    return match decode_range(raw, start, end) {
        Result.Ok(value) => value,
        Result.Err(_) => { assert(false); return String.new(""); },
    };
}

fn events(raw: Array<u8>, used: usize): Result<Array<Event>, i32> {
    var result: Array<Event> = [];
    var i: usize = 0;
    while i < used {
        let kind = raw.at(i) + 0;
        let end = scan_byte(raw, i + 1, 0);
        var event = Event.new(kind, word(raw, i + 1, end));
        i = end + 1;
        if kind == START {
            while raw.at(i) != 0 {
                let split = scan_byte(raw, i, 0);
                let last = scan_byte(raw, split + 1, 0);
                let key = word(raw, i, split);
                let value = word(raw, split + 1, last);
                if !core.result.is_ok(event.add(key, value)) { return Result.Err(INVALID_XML); }
                i = last + 1;
            }
            i += 1;
        }
        result.push(event);
    }
    return Result.Ok(result);
}

pub fn decode_bytes(input: Array<u8>): Result<Array<Event>, i32> {
    if input.len() > 2147483647 { return Result.Err(-7); }
    // Even an empty element expands into two events with its name twice.
    var raw = core.io.buffer(input.len() * 3 + 8);
    var n: i64 = 0;
    unsafe* { n = clust_std_xml_v1(input, raw); }
    if n < 0 { return Result.Err(n as i32); }
    return events(raw, n as usize);
}

pub fn parse(input: String): Result<Array<Event>, i32> { return decode_bytes(core.utf8.encode(input)); }

pub fn encode(items: Array<Event>): Result<String, i32> {
    var data: Array<u8> = [];
    var i: usize = 0;
    while i < items.len() {
        match items.at(i).write(data) {
            Result.Err(e) => { return Result.Err(e); },
            Result.Ok(_) => {},
        };
        i += 1;
    }
    // Validate the entire generated document, including names and nesting.
    var check = core.io.buffer(data.len() * 3 + 8);
    unsafe* {
        let rc = clust_std_xml_v1(data, check);
        if rc < 0 { return Result.Err(rc as i32); }
    }
    return decode(data);
}
