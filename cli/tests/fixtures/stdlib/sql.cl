use core.result.{Result, is_err, is_ok, unwrap_or};
use core.sql.Database;
use core.string.String;

fn insert(db: Database): Result<(), i32> {
    let source = String.new("INSERT INTO t(id,name,score,data,other) VALUES (?,?,?,?,?)");
    let s = match db.prepare(source) {
        Result.Ok(stmt) => stmt,
        Result.Err(e) => { return Result.Err(e); },
    };
    assert(s.parameters() == 5 && s.columns() == 0);
    assert(is_err(s.bind_null(0)) && is_err(s.bind_null(6)));
    let name = String.new("Clust's report");
    let blob: Array<u8> = [0, 255, 0];
    assert(is_ok(s.bind_i64(1, 21)));
    assert(is_ok(s.bind_text(2, name)));
    assert(is_ok(s.bind_f64(3, 3.25)));
    assert(is_ok(s.bind_blob(4, blob)));
    assert(is_ok(s.bind_null(5)));
    assert(is_ok(s.execute()));
    assert(is_err(s.execute()));
    assert(db.changes() == 1 && db.last_insert_id() == 21);
    assert(is_ok(s.reset()));
    assert(is_ok(s.bind_i64(1, 22)));
    assert(is_ok(s.bind_text(2, String.new(""))));
    let empty: Array<u8> = [];
    assert(is_ok(s.bind_blob(4, empty)));
    return s.execute();
}

fn abort_insert(db: Database): Result<(), i32> {
    assert(is_ok(db.execute(String.new("DELETE FROM t"))));
    return Result.Err(71);
}

fn string_ok(s: Result<String, i32>): String {
    return match s {
        Result.Ok(value) => value.clone(),
        Result.Err(_) => { assert(false); return String.new(""); },
    };
}

fn main(): i32 {
    let db = match core.sql.memory() {
        Result.Ok(conn) => conn,
        Result.Err(_) => { return 1; },
    };
    let schema = String.new("CREATE TABLE t(id INTEGER PRIMARY KEY,name TEXT,score REAL,data BLOB,other)");
    assert(is_ok(db.execute(schema)));
    assert(is_err(db.prepare(String.new("SELECT 1; SELECT 2"))));
    assert(is_err(db.prepare(String.new("SELECT * FROM absent"))));
    assert(!string_ok(db.error()).is_empty());
    assert(is_ok(db.transaction(insert)));
    assert(is_err(db.transaction(abort_insert)));
    let q = match db.prepare(String.new("SELECT id,name,score,data,other FROM t ORDER BY id")) {
        Result.Ok(stmt) => stmt,
        Result.Err(_) => { return 2; },
    };
    assert(q.parameters() == 0 && q.columns() == 5);
    assert(string_ok(q.column_name(1)).equals(String.new("name")));
    assert(is_err(q.text(1)) && is_err(q.execute()));
    assert(unwrap_or(q.step(), false));
    assert(unwrap_or(q.integer(0), 0) == 21);
    assert(unwrap_or(q.real(2), 0.0) == 3.25);
    assert(is_err(q.integer(2)));
    assert(q.kind(4) == core.sql.NULL);
    let name = string_ok(q.text(1));
    let data = match q.blob(3) {
        Result.Ok(bytes) => bytes,
        Result.Err(_) => { return 3; },
    };
    assert(unwrap_or(q.step(), false));
    assert(data.len() == 3 && data.at(1) == 255);
    assert(name.equals(String.new("Clust's report")));
    assert(q.kind(2) == core.sql.NULL && q.kind(3) == core.sql.BLOB);
    assert(string_ok(q.text(1)).is_empty() && is_ok(q.blob(3)));
    assert(!unwrap_or(q.step(), true));
    assert(is_err(q.step()));
    match db.close() {
        Result.Err(e) => { assert(e == core.sql.BUSY); },
        Result.Ok(_) => { return 4; },
    };
    assert(is_ok(q.close()) && is_ok(q.close()));
    assert(is_ok(db.close()) && is_ok(db.close()));
    assert(is_err(db.prepare(String.new("SELECT 1"))));
    return 0;
}
