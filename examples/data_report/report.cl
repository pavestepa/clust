// Read timestamp, operation and category columns. Write a compressed HTML
// report and print a JSON profile for the three processing stages.
use core.result.{Result, is_err};
use core.string.String;
use core.sql.Database;
use core.json.{Value, object, array, integer, text};
use core.io.stderr;

fn fail(message: str): i32 {
    stderr().write_text(String.new(message));
    return 1;
}

fn ingest(db: Database, input: Array<u8>): bool {
    let pattern = match core.regex.compile(String.new("^(read|write)$")) {
        Result.Ok(r) => r,
        Result.Err(_) => { return false; },
    };
    let stmt = match db.prepare(String.new("INSERT INTO events VALUES (?,?,?)")) {
        Result.Ok(s) => s,
        Result.Err(_) => { return false; },
    };
    var reader = core.csv.Reader.new(input, 44);
    while !reader.done() {
        let row = match reader.next() {
            Result.Ok(record) => record,
            Result.Err(_) => { return false; },
        };
        if row.len() != 3 || !pattern.matches(row.field(1)) { return false; }
        let time = match core.calendar.parse(row.field(0)) {
            Result.Ok(t) => t,
            Result.Err(_) => { return false; },
        };
        let seconds = match time.unix_seconds() {
            Result.Ok(n) => n,
            Result.Err(_) => { return false; },
        };
        if is_err(stmt.bind_i64(1, seconds)) || is_err(stmt.bind_text(2, row.field(1))) ||
            is_err(stmt.bind_text(3, row.field(2))) || is_err(stmt.execute()) || is_err(stmt.reset()) {
            return false;
        }
    }
    return true;
}

fn summary(db: Database): Result<Value, i32> {
    let query = String.new("SELECT category, operation, COUNT(*) FROM events GROUP BY category, operation ORDER BY MIN(stamp), category, operation");
    let rows = match db.prepare(query) {
        Result.Ok(s) => s,
        Result.Err(e) => { return Result.Err(e); },
    };
    var groups = array();
    while true {
        match rows.step() {
            Result.Ok(ready) => { if !ready { break; } },
            Result.Err(e) => { return Result.Err(e); },
        };
        var group = object();
        match rows.text(0) {
            Result.Ok(label) => { group.put(String.new("label"), text(label)); },
            Result.Err(e) => { return Result.Err(e); },
        };
        match rows.text(1) {
            Result.Ok(op) => { group.put(String.new("op"), text(op)); },
            Result.Err(e) => { return Result.Err(e); },
        };
        match rows.integer(2) {
            Result.Ok(count) => { group.put(String.new("count"), integer(count)); },
            Result.Err(e) => { return Result.Err(e); },
        };
        groups.push(group);
    }
    var doc = object();
    doc.put(String.new("groups"), groups);
    return Result.Ok(doc);
}

fn main(): i32 {
    let args = match core.env.args() {
        Result.Ok(values) => values,
        Result.Err(_) => { return fail("Cannot read arguments\n"); },
    };
    if args.len() != 3 { return fail("Usage: report events.csv report.html.gz\n"); }
    let timer = match core.profile.start() {
        Result.Ok(p) => p,
        Result.Err(_) => { return fail("Cannot read process counters\n"); },
    };
    var timer;
    let input = match core.fs.read_file(args.at(1)) {
        Result.Ok(data) => data,
        Result.Err(_) => { return fail("Cannot read CSV input\n"); },
    };
    let db = match core.sql.memory() {
        Result.Ok(d) => d,
        Result.Err(_) => { return fail("Cannot open SQLite database\n"); },
    };
    if is_err(db.execute(String.new("CREATE TABLE events(stamp INTEGER, operation TEXT, category TEXT)"))) {
        return fail("Cannot create events table\n");
    }
    if !ingest(db, input) { return fail("Cannot import event records\n"); }
    timer.lap(String.new("import"));
    let data = match summary(db) {
        Result.Ok(doc) => doc,
        Result.Err(_) => { return fail("Cannot summarize events\n"); },
    };
    let layout = String.new("<!doctype html><meta charset=\"utf-8\"><title>Events</title><h1>Events</h1><ul>{{#groups}}<li>{{label}} ({{op}}) &times; {{count}}</li>{{/groups}}</ul>\n");
    let template = match core.template.compile(layout) {
        Result.Ok(t) => t,
        Result.Err(_) => { return fail("Invalid report template\n"); },
    };
    let html = match template.render(data, true, 1048576) {
        Result.Ok(s) => s,
        Result.Err(_) => { return fail("Cannot render report\n"); },
    };
    timer.lap(String.new("render"));
    let out = match core.compress.gzip(core.utf8.encode(html)) {
        Result.Ok(bytes) => bytes,
        Result.Err(_) => { return fail("Cannot compress report\n"); },
    };
    if is_err(core.fs.write_file(args.at(2), out)) { return fail("Cannot write report\n"); }
    timer.lap(String.new("write"));
    let stdout = core.io.stdout();
    stdout.write_all(timer.report().bytes());
    stdout.write_text(String.new("\n"));
    return 0;
}
