use core.result.Result;
use core.string.String;

pub const INVALID: i32 = -1;
pub const MISSING: i32 = -2;
pub const DENIED: i32 = -3;
pub const EXISTS: i32 = -4;
pub const NOT_DIRECTORY: i32 = -5;
pub const EXHAUSTED: i32 = -6;
pub const OVERFLOW: i32 = -7;
pub const IO_ERROR: i32 = -8;
pub const BROKEN_PIPE: i32 = -10;
pub const IS_DIRECTORY: i32 = -11;
pub const WOULD_BLOCK: i32 = -12;
pub const NOT_EMPTY: i32 = -13;

pub fn message(code: i32): str {
    if code == INVALID { return "invalid argument or closed stream"; }
    if code == MISSING { return "not found"; }
    if code == DENIED { return "permission denied"; }
    if code == EXISTS { return "already exists"; }
    if code == NOT_DIRECTORY { return "not a directory"; }
    if code == EXHAUSTED { return "resources exhausted"; }
    if code == OVERFLOW { return "size out of range"; }
    if code == core.utf8.INVALID_UTF8 { return "invalid UTF-8"; }
    if code == BROKEN_PIPE { return "broken pipe"; }
    if code == IS_DIRECTORY { return "is a directory"; }
    if code == WOULD_BLOCK { return "operation would block"; }
    if code == NOT_EMPTY { return "directory not empty"; }
    return "I/O error";
}

extern "C" {
    fn clust_std_open_v1(path: Array<u8>, mode: i32): i32;
    fn clust_std_close_v1(fd: i32): i32;
    fn clust_std_read_v1(fd: i32, var data: Array<u8>): i64;
    fn clust_std_write_v1(fd: i32, data: Array<u8>, start: usize, count: usize): i64;
}

pub fn buffer(size: usize): Array<u8> {
    var bytes: Array<u8> = [];
    bytes.reserve(size);
    core.bytes.append_zeros(bytes, size);
    return bytes;
}

fn release(fd: i32, owned: bool): Result<(), i32> {
    if fd < 0 { return Result.Err(fd); }
    if owned {
        unsafe* {
            let code = clust_std_close_v1(fd);
            if code < 0 { return Result.Err(code); }
        }
    }
    return Result.Ok(());
}

pub enum Input { Stdin, File(String) }
pub enum Output { Stdout, Stderr, Create(String), Append(String) }

fn descriptor(path: String, mode: i32): i32 {
    let name = core.utf8.terminated(path);
    unsafe* { return clust_std_open_v1(name, mode); }
}

pub class Reader {
    fd: i32
    owned: bool

    new(source: Input) {
        let (fd, owned): (i32, bool) = match source {
            Input.Stdin => (0, false),
            Input.File(path) => (descriptor(path, 0), true),
        };
        self.fd = fd;
        self.owned = owned;
    }

    pub status(self): i32 { return if self.fd < 0 { self.fd } else { 0 }; }

    // Only the returned prefix was filled. Zero indicates EOF for a nonempty buffer.
    pub read(self, var data: Array<u8>): Result<usize, i32> {
        if self.fd < 0 { return Result.Err(self.fd); }
        unsafe* {
            let count = clust_std_read_v1(self.fd, data);
            if count < 0 { return Result.Err(count as i32); }
            return Result.Ok(count as usize);
        }
    }

    pub close(var self): Result<(), i32> {
        let fd = self.fd + 0;
        self.fd = INVALID;
        return release(fd, self.owned);
    }

    drop() { if self.fd >= 0 { release(self.fd, self.owned); } }
}

pub class Writer {
    fd: i32
    owned: bool

    new(target: Output) {
        let (fd, owned): (i32, bool) = match target {
            Output.Stdout => (1, false),
            Output.Stderr => (2, false),
            Output.Create(path) => (descriptor(path, 1), true),
            Output.Append(path) => (descriptor(path, 2), true),
        };
        self.fd = fd;
        self.owned = owned;
    }

    pub status(self): i32 { return if self.fd < 0 { self.fd } else { 0 }; }

    pub write_range(self, data: Array<u8>, start: usize, count: usize): Result<usize, i32> {
        if self.fd < 0 { return Result.Err(self.fd); }
        unsafe* {
            let n = clust_std_write_v1(self.fd, data, start, count);
            if n < 0 { return Result.Err(n as i32); }
            return Result.Ok(n as usize);
        }
    }

    pub write(self, data: Array<u8>): Result<usize, i32> {
        return self.write_range(data, 0, data.len());
    }

    pub write_prefix(self, data: Array<u8>, count: usize): Result<(), i32> {
        if self.fd < 0 { return Result.Err(self.fd); }
        if count > data.len() { return Result.Err(INVALID); }
        var offset: usize = 0;
        while offset < count {
            let n = match self.write_range(data, offset, count - offset) {
                Result.Ok(size) => size,
                Result.Err(err) => { return Result.Err(err); },
            };
            if n == 0 { return Result.Err(IO_ERROR); }
            offset += n;
        }
        return Result.Ok(());
    }

    pub write_all(self, data: Array<u8>): Result<(), i32> {
        return self.write_prefix(data, data.len());
    }

    pub write_text(self, text: String): Result<(), i32> {
        return self.write_all(core.utf8.encode(text));
    }

    pub close(var self): Result<(), i32> {
        let fd = self.fd + 0;
        self.fd = INVALID;
        return release(fd, self.owned);
    }

    drop() { if self.fd >= 0 { release(self.fd, self.owned); } }
}

pub fn stdin(): Reader { let stream = Input.Stdin; return Reader.new(stream); }
pub fn stdout(): Writer { let stream = Output.Stdout; return Writer.new(stream); }
pub fn stderr(): Writer { let stream = Output.Stderr; return Writer.new(stream); }

pub fn open_reader(path: String): Result<Reader, i32> {
    let source = Input.File(path.clone());
    let stream = Reader.new(source);
    if stream.status() < 0 { return Result.Err(stream.status()); }
    return Result.Ok(stream);
}

fn open_writer(target: Output): Result<Writer, i32> {
    let stream = Writer.new(target);
    if stream.status() < 0 { return Result.Err(stream.status()); }
    return Result.Ok(stream);
}

pub fn create_writer(path: String): Result<Writer, i32> { return open_writer(Output.Create(path.clone())); }
pub fn append_writer(path: String): Result<Writer, i32> { return open_writer(Output.Append(path.clone())); }

pub fn copy(input: Reader, output: Writer): Result<u64, i32> {
    var chunk = buffer(16384);
    var total: u64 = 0;
    while true {
        let n = match input.read(chunk) {
            Result.Ok(size) => size,
            Result.Err(err) => { return Result.Err(err); },
        };
        if n == 0 { break; }
        match output.write_prefix(chunk, n) {
            Result.Ok(_) => {},
            Result.Err(err) => { return Result.Err(err); },
        };
        if total > 18446744073709551615 - (n as u64) { return Result.Err(OVERFLOW); }
        total += n as u64;
    }
    return Result.Ok(total);
}

pub class BufferedReader {
    source: Reader
    data: Array<u8>
    cursor: usize
    end: usize

    new(source: Reader, size: usize) {
        self.source = source;
        self.data = buffer(if size == 0 { 1 } else { size });
        self.cursor = 0;
        self.end = 0;
    }

    refill(var self): Result<usize, i32> {
        if self.cursor == self.end {
            let n = match self.source.read(self.data) {
                Result.Ok(size) => size,
                Result.Err(err) => { return Result.Err(err); },
            };
            self.cursor = 0;
            self.end = n;
        }
        return Result.Ok(self.end - self.cursor);
    }

    pub read(var self, var out: Array<u8>): Result<usize, i32> {
        if out.len() == 0 { return Result.Ok(0); }
        let available = match self.refill() {
            Result.Ok(n) => n,
            Result.Err(err) => { return Result.Err(err); },
        };
        let count = if out.len() < available { out.len() } else { available };
        core.bytes.copy_range(out, 0, self.data, self.cursor, count);
        self.cursor += count;
        return Result.Ok(count);
    }

    // Append through LF, or the remaining bytes at EOF. Retain the prefix on error.
    pub read_line(var self, var line: Array<u8>): Result<usize, i32> {
        let start = line.len();
        while true {
            let available = match self.refill() {
                Result.Ok(n) => n,
                Result.Err(err) => { return Result.Err(err); },
            };
            if available == 0 { break; }
            let first = self.cursor + 0;
            while self.cursor < self.end && self.data.at(self.cursor) != 10 { self.cursor += 1; }
            let newline = self.cursor < self.end;
            if newline { self.cursor += 1; }
            core.bytes.append_range(line, self.data, first, self.cursor - first);
            if newline { break; }
        }
        return Result.Ok(line.len() - start);
    }

    pub close(var self): Result<(), i32> {
        self.cursor = self.end;
        return self.source.close();
    }
}

pub class BufferedWriter {
    target: Writer
    data: Array<u8>
    limit: usize
    sent: usize

    new(target: Writer, size: usize) {
        let bytes: Array<u8> = [];
        self.target = target;
        self.data = bytes;
        self.limit = if size == 0 { 1 } else { size };
        self.sent = 0;
    }

    pub pending(self): usize { return self.data.len() - self.sent; }

    // Preserve the unsent suffix across a short write followed by an error.
    pub flush(var self): Result<(), i32> {
        if self.target.status() < 0 { return Result.Err(self.target.status()); }
        while self.pending() > 0 {
            let n = match self.target.write_range(self.data, self.sent, self.pending()) {
                Result.Ok(size) => size,
                Result.Err(err) => { return Result.Err(err); },
            };
            if n == 0 { return Result.Err(IO_ERROR); }
            self.sent += n;
        }
        self.data.clear();
        self.sent = 0;
        return Result.Ok(());
    }

    pub write_all(var self, bytes: Array<u8>): Result<(), i32> {
        if self.target.status() < 0 { return Result.Err(self.target.status()); }
        var i: usize = 0;
        while i < bytes.len() {
            if self.data.len() == self.limit {
                match self.flush() {
                    Result.Ok(_) => {},
                    Result.Err(err) => { return Result.Err(err); },
                };
            }
            let room = self.limit - self.data.len();
            let count = if bytes.len() - i < room { bytes.len() - i } else { room };
            core.bytes.append_range(self.data, bytes, i, count);
            i += count;
        }
        return Result.Ok(());
    }

    pub write_text(var self, text: String): Result<(), i32> {
        return self.write_all(core.utf8.encode(text));
    }

    pub close(var self): Result<(), i32> {
        match self.flush() {
            Result.Ok(_) => {},
            Result.Err(err) => { return Result.Err(err); },
        };
        return self.target.close();
    }

    drop() { if self.pending() > 0 { self.flush(); } }
}
