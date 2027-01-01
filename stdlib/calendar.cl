use core.result.Result;
use core.string.String;
use core.bytes.match_text;

pub const INVALID_DATE: i32 = -40;
pub const INVALID_ZONE: i32 = -41;
pub const NONEXISTENT_TIME: i32 = -42;
const FIRST: i64 = -62135596800;
const LAST: i64 = 253402300799;

pub fn leap_year(year: i64): bool {
    return year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
}

pub fn days_in_month(year: i64, month: i64): i64 {
    if month < 1 || month > 12 { return 0; }
    if month == 2 { return if leap_year(year) { 29 } else { 28 }; }
    if month == 4 || month == 6 || month == 9 || month == 11 { return 30; }
    return 31;
}

// Number of days since 1970-01-01. The supported civil years are 1..9999.
fn jan(year: i64): i64 {
    let n = year - 1;
    return n * 365 + n / 4 - n / 100 + n / 400 - 719162;
}

fn days(year: i64, month: i64, day: i64): i64 {
    var count = jan(year) + day - 1;
    var m: i64 = 1;
    while m < month { count += days_in_month(year, m); m += 1; }
    return count;
}

fn year_of(day: i64): i64 {
    var low: i64 = 1;
    var high: i64 = 10000;
    while low + 1 < high {
        let middle = (low + high) / 2;
        if jan(middle) <= day { low = middle; } else { high = middle; }
    }
    return low;
}

fn padded(var s: String, n: i64, width: usize) {
    let value = core.strconv.format_i64(n);
    var size = str_byte_len(value);
    while size < width { s.append("0"); size += 1; }
    s.append(value);
}

[Copy] pub struct DateTime {
    pub year: i64
    pub month: i64
    pub day: i64
    pub hour: i64
    pub minute: i64
    pub second: i64
    pub nanos: i64
    pub offset: i64

    new(y: i64, m: i64, d: i64, h: i64, min: i64, sec: i64, nanos: i64, offset: i64) {
        self.year = y;
        self.month = m;
        self.day = d;
        self.hour = h;
        self.minute = min;
        self.second = sec;
        self.nanos = nanos;
        self.offset = offset;
    }

    pub valid(self): bool {
        return self.year >= 1 && self.year <= 9999 && self.day > 0 &&
            self.day <= days_in_month(self.year, self.month) &&
            self.hour >= 0 && self.hour < 24 && self.minute >= 0 && self.minute < 60 &&
            self.second >= 0 && self.second < 60 && self.nanos >= 0 && self.nanos < 1000000000 &&
            self.offset >= -89999 && self.offset <= 93599;
    }

    pub unix_seconds(self): Result<i64, i32> {
        if !self.valid() { return Result.Err(INVALID_DATE); }
        return Result.Ok(days(self.year, self.month, self.day) * 86400 +
            self.hour * 3600 + self.minute * 60 + self.second - self.offset);
    }

    // Sunday is zero.
    pub weekday(self): i64 {
        if !self.valid() { return -1; }
        return (days(self.year, self.month, self.day) + 719163) % 7;
    }

    pub rfc3339(self): Result<String, i32> {
        if !self.valid() || self.offset % 60 != 0 || self.offset <= -86400 || self.offset >= 86400 {
            return Result.Err(INVALID_DATE);
        }
        var s = String.new("");
        padded(s, self.year, 4);
        s.append("-");
        padded(s, self.month, 2);
        s.append("-");
        padded(s, self.day, 2);
        s.append("T");
        padded(s, self.hour, 2);
        s.append(":");
        padded(s, self.minute, 2);
        s.append(":");
        padded(s, self.second, 2);
        if self.nanos != 0 {
            s.append(".");
            var fraction = self.nanos + 0;
            var digits: usize = 9;
            while fraction % 10 == 0 { fraction = fraction / 10; digits -= 1; }
            padded(s, fraction, digits);
        }
        if self.offset == 0 { s.append("Z"); }
        else {
            var zone = self.offset + 0;
            if zone < 0 { s.append("-"); zone = 0 - zone; } else { s.append("+"); }
            padded(s, zone / 3600, 2);
            s.append(":");
            padded(s, (zone / 60) % 60, 2);
        }
        return Result.Ok(s);
    }
}

pub fn from_unix(seconds: i64, nanos: i64, offset: i64): Result<DateTime, i32> {
    if offset < -89999 || offset > 93599 || seconds < FIRST - offset || seconds > LAST - offset ||
        nanos < 0 || nanos >= 1000000000 { return Result.Err(INVALID_DATE); }
    let local = seconds + offset;
    let rem = (local - FIRST) % 86400;
    let day = (local - rem) / 86400;
    let y = year_of(day);
    var month: i64 = 1;
    var d = day - jan(y);
    while d >= days_in_month(y, month) { d -= days_in_month(y, month); month += 1; }
    return Result.Ok(DateTime.new(y, month, d + 1, rem / 3600, (rem / 60) % 60, rem % 60, nanos, offset));
}

fn decimal(s: String, pos: usize, n: usize): i64 {
    var value: i64 = 0;
    var i: usize = 0;
    while i < n {
        let c = s.at(pos + i);
        if c < 48 || c > 57 { return -1; }
        value = value * 10 + ((c - 48) as i64);
        i += 1;
    }
    return value;
}

pub fn parse(s: String): Result<DateTime, i32> {
    if s.len() < 20 || s.at(4) != 45 || s.at(7) != 45 || (s.at(10) != 84 && s.at(10) != 116) ||
        s.at(13) != 58 || s.at(16) != 58 { return Result.Err(INVALID_DATE); }
    var i: usize = 19;
    var nanos: i64 = 0;
    if s.at(i) == 46 {
        i += 1;
        let first = i;
        while i < s.len() && s.at(i) >= 48 && s.at(i) <= 57 { i += 1; }
        if i == first || i - first > 9 { return Result.Err(INVALID_DATE); }
        nanos = decimal(s, first, i - first);
        var digits = i - first;
        while digits < 9 { nanos = nanos * 10; digits += 1; }
    }
    var offset: i64 = 0;
    if i + 6 == s.len() && (s.at(i) == 43 || s.at(i) == 45) && s.at(i + 3) == 58 {
        let hour = decimal(s, i + 1, 2);
        let minute = decimal(s, i + 4, 2);
        if hour < 0 || hour > 23 || minute < 0 || minute > 59 { return Result.Err(INVALID_DATE); }
        offset = hour * 3600 + minute * 60;
        if s.at(i) == 45 { offset = 0 - offset; }
    } else if i + 1 != s.len() || (s.at(i) != 90 && s.at(i) != 122) { return Result.Err(INVALID_DATE); }
    let value = DateTime.new(decimal(s, 0, 4), decimal(s, 5, 2), decimal(s, 8, 2),
        decimal(s, 11, 2), decimal(s, 14, 2), decimal(s, 17, 2), nanos, offset);
    if !value.valid() { return Result.Err(INVALID_DATE); }
    return Result.Ok(value);
}
// TZif v2+ stores a 64-bit transition table and a POSIX rule for later years.
// Decode signed big-endian values without an out-of-range unsigned cast.
fn signed(data: Array<u8>, at: usize, count: usize): i64 {
    var value = data.at(at) as i64;
    if value >= 128 { value -= 256; }
    var i: usize = 1;
    while i < count {
        value = value * 256 + (data.at(at + i) as i64);
        i += 1;
    }
    return value;
}

fn size(data: Array<u8>, at: usize): usize {
    let n = signed(data, at, 4);
    if n < 0 { return data.len() + 1; }
    return n as usize;
}

fn block_end(data: Array<u8>, pos: usize, width: usize): usize {
    if pos + 44 > data.len() || !match_text(data, pos, "TZif") { return 0; }
    let count = size(data, pos + 32);
    let types = size(data, pos + 36);
    if types == 0 || types > 256 { return 0; }
    let end = pos + 44 + count * (width + 1) + types * 6 + size(data, pos + 40) +
        size(data, pos + 28) * (width + 4) + size(data, pos + 24) + size(data, pos + 20);
    return if end > data.len() { 0 } else { end };
}

[Copy] struct Rule {
    month: i64
    week: i64
    weekday: i64
    seconds: i64

    new(m: i64, w: i64, d: i64, sec: i64) {
        self.month = m;
        self.week = w;
        self.weekday = d;
        self.seconds = sec;
    }

    pub transition(self, year: i64, previous: i64): i64 {
        let start = days(year, self.month, 1);
        let first = (start + 719163) % 7;
        var day = (self.weekday + 7 - first) % 7 + (self.week - 1) * 7 + 1;
        if day > days_in_month(year, self.month) { day -= 7; }
        return (start + day - 1) * 86400 + self.seconds - previous;
    }
}

[Copy] struct Future {
    pub standard: i64
    pub daylight: i64
    start: Rule
    end: Rule

    new(standard: i64, daylight: i64, start: Rule, end: Rule) {
        self.standard = standard;
        self.daylight = daylight;
        self.start = start;
        self.end = end;
    }

    pub offset(self, t: i64): i64 {
        if self.standard == self.daylight { return self.standard; }
        let year = year_of((t + self.standard - FIRST) / 86400 - 719162);
        let a = self.start.transition(year, self.standard);
        let b = self.end.transition(year, self.daylight);
        if (a < b && t >= a && t < b) || (a > b && (t >= a || t < b)) { return self.daylight; }
        return self.standard;
    }
}

fn constant(offset: i64): Future {
    let empty = Rule.new(1, 1, 0, 0);
    return Future.new(offset, offset, empty, empty);
}

class Footer {
    raw: Array<u8>
    i: usize
    bad: bool

    new(raw: Array<u8>) { self.raw = raw; self.i = 0; self.bad = false; }

    byte(self): u8 {
        if self.i >= self.raw.len() { return 0; }
        return self.raw.at(self.i) + 0;
    }

    take(var self, c: u8): bool {
        if self.byte() != c { return false; }
        self.i += 1;
        return true;
    }

    name(var self) {
        if self.take(60) {
            while self.byte() != 0 && self.byte() != 62 { self.i += 1; }
            if !self.take(62) { self.bad = true; }
        } else {
            let start = self.i + 0;
            while (self.byte() >= 65 && self.byte() <= 90) || (self.byte() >= 97 && self.byte() <= 122) {
                self.i += 1;
            }
            if self.i - start < 3 { self.bad = true; }
        }
    }

    number(var self, lo: i64, hi: i64): i64 {
        let first = self.i + 0;
        var n: i64 = 0;
        while self.byte() >= 48 && self.byte() <= 57 {
            n = n * 10 + ((self.byte() - 48) as i64);
            self.i += 1;
            if n > hi { self.bad = true; return lo; }
        }
        if n < lo || self.i == first { self.bad = true; }
        return n;
    }

    clock(var self): i64 {
        let negative = self.take(45);
        if !negative { self.take(43); }
        var n = self.number(0, 167) * 3600;
        if self.take(58) {
            n += self.number(0, 59) * 60;
            if self.take(58) { n += self.number(0, 59); }
        }
        return if negative { 0 - n } else { n };
    }

    rule(var self): Rule {
        if !self.take(44) || !self.take(77) { self.bad = true; }
        let m = self.number(1, 12);
        if !self.take(46) { self.bad = true; }
        let w = self.number(1, 5);
        if !self.take(46) { self.bad = true; }
        let d = self.number(0, 6);
        var t: i64 = 7200;
        if self.take(47) { t = self.clock(); }
        return Rule.new(m, w, d, t);
    }

    pub read(var self): Result<Future, i32> {
        self.name();
        let base: i64 = 0 - self.clock();
        if self.bad || base < -89999 || base > 93599 { return Result.Err(INVALID_ZONE); }
        if self.i == self.raw.len() { return Result.Ok(constant(base)); }
        self.name();
        var dst = base + 3600;
        if self.byte() != 44 { dst = 0 - self.clock(); }
        let start = self.rule();
        let end = self.rule();
        if self.bad || self.i != self.raw.len() || dst < -89999 || dst > 93599 { return Result.Err(INVALID_ZONE); }
        return Result.Ok(Future.new(base, dst, start, end));
    }
}

pub class Zone {
    transitions: Array<i64>
    offsets: Array<i64>
    rules: Future

    new(transitions: Array<i64>, offsets: Array<i64>, rules: Future) {
        self.transitions = transitions;
        self.offsets = offsets;
        self.rules = rules;
    }

    offset(self, t: i64): i64 {
        var low: usize = 0;
        var high = self.transitions.len();
        if high == 0 || t > self.transitions.at(high - 1) { return self.rules.offset(t); }
        while low < high {
            let mid = low + (high - low) / 2;
            if t < self.transitions.at(mid) { high = mid; }
            else { low = mid + 1; }
        }
        return self.offsets.at(low) + 0;
    }

    pub at(self, seconds: i64, nanos: i64): Result<DateTime, i32> {
        if seconds < FIRST - 93599 || seconds > LAST + 89999 { return Result.Err(INVALID_DATE); }
        return from_unix(seconds, nanos, self.offset(seconds));
    }

    // Interpret the input's civil fields in this zone. Both sides of a
    // repeated hour are possible. A skipped local time has no candidate.
    pub local(self, wall: DateTime, prefer_late: bool): Result<DateTime, i32> {
        if !wall.valid() { return Result.Err(INVALID_DATE); }
        let local = days(wall.year, wall.month, wall.day) * 86400 +
            wall.hour * 3600 + wall.minute * 60 + wall.second;
        var found = false;
        var best: i64 = 0;
        var i: usize = 0;
        while i < self.offsets.len() + 2 {
            var offset = self.rules.standard + 0;
            if i < self.offsets.len() { offset = self.offsets.at(i) + 0; }
            else if i > self.offsets.len() { offset = self.rules.daylight + 0; }
            let t = local - offset;
            if self.offset(t) == offset && (!found || (prefer_late && t > best) || (!prefer_late && t < best)) {
                found = true;
                best = t;
            }
            i += 1;
        }
        if !found { return Result.Err(NONEXISTENT_TIME); }
        return self.at(best, wall.nanos);
    }

    pub now(self): Result<DateTime, i32> {
        return match core.time.system_time() {
            Result.Err(e) => Result.Err(e),
            Result.Ok(clock) => {
                let elapsed = clock.since_epoch();
                self.at(elapsed.as_secs() as i64, (elapsed.as_nanos() % 1000000000) as i64)
            },
        };
    }
}

pub fn fixed(offset: i64): Result<Zone, i32> {
    if offset < -89999 || offset > 93599 { return Result.Err(INVALID_ZONE); }
    let times: Array<i64> = [];
    let offsets: Array<i64> = [offset];
    return Result.Ok(Zone.new(times, offsets, constant(offset)));
}

fn zone_file(raw: Array<u8>): Result<Zone, i32> {
    let position = block_end(raw, 0, 4);
    if position == 0 || raw.at(4) < 50 || raw.at(4) > 52 { return Result.Err(INVALID_ZONE); }
    let end = block_end(raw, position, 8);
    if end == 0 || end + 2 > raw.len() || raw.at(end) != 10 || raw.at(raw.len() - 1) != 10 ||
        size(raw, position + 28) != 0 { return Result.Err(INVALID_ZONE); }
    let count = size(raw, position + 32);
    let types = size(raw, position + 36);
    let start = position + 44;
    let indices = start + count * 8;
    let records = indices + count;
    var times: Array<i64> = [];
    var offsets: Array<i64> = [];
    var i: usize = 0;
    while i <= count {
        var index: usize = 0;
        if i > 0 {
            let t = signed(raw, start + (i - 1) * 8, 8);
            if i > 1 && t <= times.at(i - 2) { return Result.Err(INVALID_ZONE); }
            times.push(t);
            index = raw.at(indices + i - 1) as usize;
            if index >= types { return Result.Err(INVALID_ZONE); }
        }
        let offset = signed(raw, records + index * 6, 4);
        if offset < -89999 || offset > 93599 { return Result.Err(INVALID_ZONE); }
        offsets.push(offset);
        i += 1;
    }
    var rules = constant(offsets.at(count));
    if end + 2 < raw.len() {
        var tail: Array<u8> = [];
        core.bytes.append_range(tail, raw, end + 1, raw.len() - end - 2);
        var footer = Footer.new(tail);
        match footer.read() {
            Result.Ok(value) => { rules = value; },
            Result.Err(e) => { return Result.Err(e); },
        };
    }
    return Result.Ok(Zone.new(times, offsets, rules));
}

pub fn load_zone(name: String): Result<Zone, i32> {
    if name.equals(String.new("UTC")) { return fixed(0); }
    if name.len() == 0 || name.len() > 255 || name.starts_with("/") || name.contains("//") {
        return Result.Err(INVALID_ZONE);
    }
    var i: usize = 0;
    while i < name.len() {
        let c = name.at(i);
        if !((c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 48 && c <= 57) ||
            c == 95 || c == 45 || c == 43 || c == 47) { return Result.Err(INVALID_ZONE); }
        i += 1;
    }
    var path = String.new("/usr/share/zoneinfo/");
    path.append_string(name);
    return match core.fs.read_file(path) {
        Result.Ok(raw) => zone_file(raw),
        Result.Err(e) => Result.Err(e),
    };
}
