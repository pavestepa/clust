use core.string.String;
use core.vec.Vec;
use core.result.Result;

#[link("c")]
extern "C" {
    fn fopen(path: *u8, mode: *u8): var *u8;
    fn fileno(handle: *u8): i32;
    fn fclose(handle: var *u8): i32;
}

pub enum FileMode {
    Read,
    Update,
    Create,
}

// The C stream owns its descriptor. An asynchronous read duplicates the
// descriptor before suspension and never retains the temporary path buffer.
pub class File {
    handle: var *u8
    writable: bool

    new(path: String, access: FileMode) {
        var bytes = Vec<u8>.new();
        var valid = true;
        var index: usize = 0;
        while index < path.len() {
            let byte = path.byte_at(index);
            if byte == 0 { valid = false; }
            bytes.push(byte);
            index += 1;
        }
        bytes.push(0);
        let (mode, writable): ({u8; 4}, bool) = match access {
            FileMode.Read => ({114, 98, 0, 0}, false),
            FileMode.Update => ({114, 43, 98, 0}, true),
            FileMode.Create => ({119, 43, 98, 0}, true),
        };
        self.writable = writable;
        unsafe* {
            if valid {
                let ref first = bytes.at(0);
                self.handle = fopen(&first, &mode[0]);
            } else {
                self.handle = (0 as usize) as var *u8;
            }
        }
    }

    pub is_open(self): bool {
        unsafe* { return (self.handle as usize) != 0; }
    }

    pub read_at(self, offset: u64): async Result<(usize, {u8; 4096}), i32> {
        if !self.is_open() { return Result.Err(-1); }
        unsafe* {
            let fd = fileno(self.handle as *u8);
            if fd < 0 { return Result.Err(-1); }
            let (count, data) = file_read_block(fd, offset);
            if count < 0 { return Result.Err(count); }
            return Result.Ok((count as usize, data));
        }
    }

    // Returns the number of bytes accepted; callers may resubmit a short write.
    pub write_at(self, offset: u64, data: {u8; 4096}, count: usize): async Result<usize, i32> {
        return self.write_range_at(offset, data, 0, count);
    }

    pub write_range_at(self, offset: u64, data: {u8; 4096}, start: usize, count: usize): async Result<usize, i32> {
        if !self.is_open() || !self.writable { return Result.Err(-1); }
        unsafe* {
            let fd = fileno(self.handle as *u8);
            if fd < 0 { return Result.Err(-1); }
            let written = file_write_block(fd, offset, data, start, count);
            if written < 0 { return Result.Err(written); }
            return Result.Ok(written as usize);
        }
    }

    // Retry short writes without shifting the original buffer or wrapping the offset.
    pub write_all_at(self, offset: u64, data: {u8; 4096}, count: usize): async Result<(), i32> {
        if !self.is_open() || !self.writable { return Result.Err(-1); }
        if count > 4096 { return Result.Err(-1); }
        let maximum: u64 = 18446744073709551615;
        if count > 0 && offset > maximum - ((count - 1) as u64) { return Result.Err(-1); }
        var cursor: usize = 0;
        while cursor < count {
            let written = match self.write_range_at(offset + (cursor as u64), data, cursor, count - cursor) {
                Result.Ok(n) => n,
                Result.Err(err) => { return Result.Err(err); },
            };
            if written == 0 || written > count - cursor { return Result.Err(-1); }
            cursor += written;
        }
        return Result.Ok(());
    }

    drop() {
        unsafe* { if (self.handle as usize) != 0 { fclose(self.handle); } }
    }
}

pub fn open(path: str): Result<File, i32> {
    return open_mode(path, FileMode.Read);
}

// Open an existing file for offset reads and writes without truncating it.
pub fn open_update(path: str): Result<File, i32> {
    return open_mode(path, FileMode.Update);
}

// Create or truncate a file. The result supports both offset reads and writes.
pub fn create(path: str): Result<File, i32> {
    return open_mode(path, FileMode.Create);
}

fn open_mode(path: str, mode: FileMode): Result<File, i32> {
    let text = String.new(path);
    let file = File.new(text, mode);
    if file.is_open() { return Result.Ok(file); }
    return Result.Err(-1);
}

// Synchronous operations for command-line programs. These use sequential
// descriptors independently of File's asynchronous positional operations.
extern "C" {
    fn clust_std_stat_v1(path: Array<u8>, var kind: Array<u8>): i64;
    fn clust_std_mkdir_v1(path: Array<u8>): i32;
    fn clust_std_remove_v1(path: Array<u8>, directory: i32): i32;
    fn clust_std_list_v1(path: Array<u8>, var out: Array<u8>): i64;
}

[Copy] pub class Metadata {
    pub size: u64
    kind: u8

    new(size: u64, kind: u8) {
        self.size = size;
        self.kind = kind;
    }

    pub is_file(self): bool { return self.kind == 1; }
    pub is_dir(self): bool { return self.kind == 2; }
}

pub fn metadata(path: String): Result<Metadata, i32> {
    let name = core.utf8.terminated(path);
    var kind: Array<u8> = [0];
    unsafe* {
        let size = clust_std_stat_v1(name, kind);
        if size < 0 { return Result.Err(size as i32); }
        return Result.Ok(Metadata.new(size as u64, kind.at(0)));
    }
}

pub fn exists(path: String): Result<bool, i32> {
    return match metadata(path) {
        Result.Ok(_) => Result.Ok(true),
        Result.Err(err) => {
            if err == core.io.MISSING || err == core.io.NOT_DIRECTORY { return Result.Ok(false); }
            Result.Err(err)
        },
    };
}

fn check_status(code: i32): Result<(), i32> {
    if code < 0 { return Result.Err(code); }
    return Result.Ok(());
}

pub fn create_dir(path: String): Result<(), i32> {
    let name = core.utf8.terminated(path);
    unsafe* { return check_status(clust_std_mkdir_v1(name)); }
}

pub fn remove_dir(path: String): Result<(), i32> {
    let name = core.utf8.terminated(path);
    unsafe* { return check_status(clust_std_remove_v1(name, 1)); }
}

pub fn remove_file(path: String): Result<(), i32> {
    let name = core.utf8.terminated(path);
    unsafe* { return check_status(clust_std_remove_v1(name, 0)); }
}

// Entry names only, in host order. Never include "." or "..".
pub fn read_dir(path: String): Result<Array<String>, i32> {
    let name = core.utf8.terminated(path);
    var data = core.io.buffer(1024);
    var count: i64 = 0;
    while true {
        unsafe* { count = clust_std_list_v1(name, data); }
        if count < 0 { return Result.Err(count as i32); }
        if (count as usize) <= data.len() { break; }
        data = core.io.buffer(count as usize);
    }
    var entries: Array<String> = [];
    var start: usize = 0;
    while start < (count as usize) {
        let end = core.bytes.scan_byte(data, start, 0);
        match core.utf8.decode_range(data, start, end) {
            Result.Ok(item) => { entries.push(item); },
            Result.Err(err) => { return Result.Err(err); },
        };
        start = end + 1;
    }
    return Result.Ok(entries);
}

pub fn read_file(path: String): Result<Array<u8>, i32> {
    var reader = match core.io.open_reader(path) {
        Result.Ok(stream) => stream,
        Result.Err(err) => { return Result.Err(err); },
    };
    var out: Array<u8> = [];
    var chunk = core.io.buffer(16384);
    while true {
        let n = match reader.read(chunk) {
            Result.Ok(count) => count,
            Result.Err(err) => { return Result.Err(err); },
        };
        if n == 0 { break; }
        core.bytes.append_range(out, chunk, 0, n);
    }
    return match reader.close() {
        Result.Ok(_) => Result.Ok(out),
        Result.Err(err) => Result.Err(err),
    };
}

pub fn read_text(path: String): Result<String, i32> {
    return match read_file(path) {
        Result.Ok(data) => core.utf8.decode(data),
        Result.Err(err) => Result.Err(err),
    };
}

fn save(path: String, data: Array<u8>, append: bool): Result<(), i32> {
    let opened = if append { core.io.append_writer(path) } else { core.io.create_writer(path) };
    var writer = match opened {
        Result.Ok(stream) => stream,
        Result.Err(err) => { return Result.Err(err); },
    };
    match writer.write_all(data) {
        Result.Ok(_) => {},
        Result.Err(err) => { return Result.Err(err); },
    };
    return writer.close();
}

pub fn write_file(path: String, data: Array<u8>): Result<(), i32> {
    return save(path, data, false);
}

pub fn append_file(path: String, data: Array<u8>): Result<(), i32> {
    return save(path, data, true);
}

pub fn write_text(path: String, text: String): Result<(), i32> {
    return write_file(path, core.utf8.encode(text));
}
