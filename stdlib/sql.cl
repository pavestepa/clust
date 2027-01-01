use core.result.Result;
use core.string.String;
use core.utf8.{encode, decode, terminated};

pub const INTEGER: i32 = 1;
pub const REAL: i32 = 2;
pub const TEXT: i32 = 3;
pub const BLOB: i32 = 4;
pub const NULL: i32 = 5;
pub const BUSY: i32 = -1005;
pub const CONSTRAINT: i32 = -1019;

extern "C" {
    fn clust_std_sql_new_v1(): u64;
    fn clust_std_sql_ref_v1(id: u64, retain: i32);
    fn clust_std_sql_init_v1(id: u64, parent: u64, source: Array<u8>): i32;
    fn clust_std_sql_control_v1(id: u64, op: i32, index: usize): i64;
    fn clust_std_sql_bind_v1(id: u64, index: usize, kind: i32, integer: i64, real: f64, data: Array<u8>): i32;
    fn clust_std_sql_integer_v1(id: u64, index: usize): i64;
    fn clust_std_sql_real_v1(id: u64, index: usize): f64;
    fn clust_std_sql_bytes_v1(id: u64, kind: i32, index: usize, var out: Array<u8>): i64;
}

fn status(rc: i32): Result<(), i32> {
    if rc < 0 { return Result.Err(rc); }
    return Result.Ok(());
}

class Handle {
    pub id: u64
    new(id: u64) { self.id = id; }

    pub clone(self): Handle {
        unsafe* { clust_std_sql_ref_v1(self.id, 1); }
        return Handle.new(self.id);
    }

    pub control(self, op: i32, index: usize): i64 {
        unsafe* { return clust_std_sql_control_v1(self.id, op, index); }
    }

    pub bytes(self, kind: i32, index: usize): Result<Array<u8>, i32> {
        var empty: Array<u8> = [];
        unsafe* {
            let n = clust_std_sql_bytes_v1(self.id, kind, index, empty);
            if n < 0 { return Result.Err(n as i32); }
            var buf = core.io.buffer(n as usize);
            let rc = clust_std_sql_bytes_v1(self.id, kind, index, buf);
            if rc != n { return Result.Err(-8); }
            return Result.Ok(buf);
        }
    }

    pub string(self, kind: i32, index: usize): Result<String, i32> {
        return match self.bytes(kind, index) {
            Result.Ok(data) => decode(data),
            Result.Err(e) => Result.Err(e),
        };
    }

    drop() { unsafe* { clust_std_sql_ref_v1(self.id, 0); } }
}

fn create(parent: u64, source: String): Result<Handle, i32> {
    let name = terminated(source);
    if name.len() < 2 { return Result.Err(-1); }
    unsafe* {
        let id = clust_std_sql_new_v1();
        if id == 0 { return Result.Err(-6); }
        let handle = Handle.new(id);
        let rc = clust_std_sql_init_v1(id, parent, name);
        if rc != 0 { return Result.Err(rc); }
        return Result.Ok(handle);
    }
}

pub class Statement {
    handle: Handle
    new(handle: Handle) { self.handle = handle; }

    pub close(self): Result<(), i32> { return status(self.handle.control(0, 0) as i32); }
    pub reset(self): Result<(), i32> { return status(self.handle.control(2, 0) as i32); }
    pub columns(self): i32 { return self.handle.control(3, 0) as i32; }
    pub parameters(self): i32 { return self.handle.control(5, 0) as i32; }
    pub column_name(self, i: usize): Result<String, i32> { return self.handle.string(1, i); }
    pub kind(self, i: usize): i32 { return self.handle.control(4, i) as i32; }

    bind(self, i: usize, kind: i32, n: i64, f: f64, data: Array<u8>): Result<(), i32> {
        unsafe* { return status(clust_std_sql_bind_v1(self.handle.id, i, kind, n, f, data)); }
    }

    // Bind positions are one-based. Result columns are zero-based.
    pub bind_null(self, i: usize): Result<(), i32> { return self.bind(i, NULL, 0, 0.0, core.io.buffer(0)); }
    pub bind_i64(self, i: usize, n: i64): Result<(), i32> { return self.bind(i, INTEGER, n, 0.0, core.io.buffer(0)); }
    pub bind_f64(self, i: usize, f: f64): Result<(), i32> { return self.bind(i, REAL, 0, f, core.io.buffer(0)); }
    pub bind_text(self, i: usize, s: String): Result<(), i32> { return self.bind(i, TEXT, 0, 0.0, encode(s)); }
    pub bind_blob(self, i: usize, data: Array<u8>): Result<(), i32> { return self.bind(i, BLOB, 0, 0.0, data); }

    pub step(self): Result<bool, i32> {
        let rc = self.handle.control(1, 0);
        if rc < 0 { return Result.Err(rc as i32); }
        return Result.Ok(rc == 1);
    }

    pub execute(self): Result<(), i32> {
        if self.columns() != 0 { return Result.Err(-1); }
        return status(self.handle.control(1, 0) as i32);
    }

    pub integer(self, i: usize): Result<i64, i32> {
        if self.kind(i) != INTEGER { return Result.Err(-1); }
        unsafe* { return Result.Ok(clust_std_sql_integer_v1(self.handle.id, i)); }
    }

    pub real(self, i: usize): Result<f64, i32> {
        if self.kind(i) != REAL { return Result.Err(-1); }
        unsafe* { return Result.Ok(clust_std_sql_real_v1(self.handle.id, i)); }
    }

    pub text(self, i: usize): Result<String, i32> { return self.handle.string(TEXT, i); }
    pub blob(self, i: usize): Result<Array<u8>, i32> { return self.handle.bytes(BLOB, i); }
}

class Rollback {
    handle: Handle
    active: bool
    new(handle: Handle) { self.handle = handle; self.active = true; }
    pub committed(var self) { self.active = false; }
    drop() { if self.active { self.handle.control(8, 0); } }
}

pub class Database {
    handle: Handle
    new(handle: Handle) { self.handle = handle; }

    pub close(self): Result<(), i32> { return status(self.handle.control(0, 0) as i32); }
    pub error(self): Result<String, i32> { return self.handle.string(0, 0); }
    pub last_insert_id(self): i64 { return self.handle.control(6, 0); }
    pub changes(self): i64 { return self.handle.control(7, 0); }

    pub prepare(self, sql: String): Result<Statement, i32> {
        return match create(self.handle.id, sql) {
            Result.Ok(handle) => Result.Ok(Statement.new(handle)),
            Result.Err(e) => Result.Err(e),
        };
    }

    pub execute(self, sql: String): Result<(), i32> {
        return match self.prepare(sql) {
            Result.Ok(stmt) => stmt.execute(),
            Result.Err(e) => Result.Err(e),
        };
    }

    pub transaction(self, action: (Database) => Result<(), i32>): Result<(), i32> {
        match self.execute(String.new("BEGIN IMMEDIATE")) {
            Result.Err(e) => { return Result.Err(e); },
            Result.Ok(_) => {},
        };
        var guard = Rollback.new(self.handle.clone());
        match action(self) {
            Result.Err(e) => { return Result.Err(e); },
            Result.Ok(_) => {},
        };
        match self.execute(String.new("COMMIT")) {
            Result.Err(e) => { return Result.Err(e); },
            Result.Ok(_) => { guard.committed(); },
        };
        return Result.Ok(());
    }
}

pub fn open(path: String): Result<Database, i32> {
    return match create(0, path) {
        Result.Ok(handle) => Result.Ok(Database.new(handle)),
        Result.Err(e) => Result.Err(e),
    };
}

pub fn memory(): Result<Database, i32> { return open(String.new(":memory:")); }
