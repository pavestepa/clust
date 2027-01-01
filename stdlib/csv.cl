use core.result.Result;
use core.string.String;
use core.utf8.{encode, decode};

pub const INVALID_CSV: i32 = -37;
pub const EOF: i32 = -25;

fn valid(separator: u8): bool {
    return separator > 0 && separator < 128 && separator != 34 && separator != 10 && separator != 13;
}

pub class Record {
    fields: Array<String>

    new(fields: Array<String>) { self.fields = fields; }

    pub len(self): usize { return self.fields.len(); }
    pub field(self, index: usize): String { return self.fields.at(index).clone(); }

    pub write(self, var out: Array<u8>, separator: u8): Result<(), i32> {
        if !valid(separator) || self.len() == 0 { return Result.Err(-1); }
        var i: usize = 0;
        while i < self.len() {
            if i != 0 { out.push(separator); }
            let ref field = self.fields.at(i);
            var quote = field.len() == 0 && self.len() == 1;
            var j: usize = 0;
            while j < field.len() {
                let b = field.at(j);
                if b == separator || b == 34 || b == 10 || b == 13 { quote = true; break; }
                j += 1;
            }
            if quote { out.push(34); }
            j = 0;
            while j < field.len() {
                let b = field.at(j);
                if b == 34 { out.push(34); }
                out.push(b + 0);
                j += 1;
            }
            if quote { out.push(34); }
            i += 1;
        }
        out.push(13);
        out.push(10);
        return Result.Ok(());
    }
}

pub class Reader {
    data: Array<u8>
    separator: u8
    position: usize

    new(data: Array<u8>, separator: u8) {
        self.data = data;
        self.separator = separator;
        self.position = 0;
    }

    pub offset(self): usize { return self.position; }
    pub done(self): bool { return self.position == self.data.len(); }

    // Scan with a local cursor. On malformed input the record is not consumed.
    pub next(var self): Result<Record, i32> {
        if !valid(self.separator) { return Result.Err(-1); }
        if self.done() { return Result.Err(EOF); }
        var fields: Array<String> = [];
        var i = self.position + 0;
        while true {
            var field: Array<u8> = [];
            var quoted = i < self.data.len() && self.data.at(i) == 34;
            if quoted { i += 1; }
            while i < self.data.len() {
                let b = self.data.at(i);
                if !quoted && (b == self.separator || b == 10 || b == 13) { break; }
                i += 1;
                if b == 34 {
                    if !quoted { return Result.Err(INVALID_CSV); }
                    if i == self.data.len() || self.data.at(i) != 34 { quoted = false; break; }
                    i += 1;
                }
                field.push(b + 0);
            }
            if quoted { return Result.Err(INVALID_CSV); }
            match decode(field) {
                Result.Ok(text) => { fields.push(text); },
                Result.Err(e) => { return Result.Err(e); },
            };
            if i == self.data.len() { break; }
            let c = self.data.at(i);
            i += 1;
            if c == 10 { break; }
            if c == 13 && i < self.data.len() && self.data.at(i) == 10 { i += 1; break; }
            if c != self.separator { return Result.Err(INVALID_CSV); }
        }
        self.position = i;
        return Result.Ok(Record.new(fields));
    }
}

pub fn parse(input: String, separator: u8): Result<Array<Record>, i32> {
    if !valid(separator) { return Result.Err(-1); }
    var reader = Reader.new(encode(input), separator);
    var rows: Array<Record> = [];
    while !reader.done() {
        match reader.next() {
            Result.Ok(row) => { rows.push(row); },
            Result.Err(e) => { return Result.Err(e); },
        };
    }
    return Result.Ok(rows);
}

pub fn format(rows: Array<Record>, separator: u8): Result<String, i32> {
    if !valid(separator) { return Result.Err(-1); }
    var out: Array<u8> = [];
    var i: usize = 0;
    while i < rows.len() {
        match rows.at(i).write(out, separator) {
            Result.Ok(_) => {},
            Result.Err(e) => { return Result.Err(e); },
        };
        i += 1;
    }
    return decode(out);
}
