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
