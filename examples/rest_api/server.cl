use core.http.{Server, Handler, Connection, Head, Headers};
use core.json.{decode, object, text, integer};
use core.net.{Address, listen_at};
use core.result.Result;
use core.string.String;
use core.sync.AtomicI64;

fn error_reply(var conn: Connection, code: usize, message: str): async {
    var body = object();
    body.put(String.new("error"), text(String.new(message)));
    conn.reply_json(code, body);
}

fn update(var conn: Connection, value: AtomicI64): async bool {
    let data = match conn.collect(65536) {
        Result.Ok(bytes) => bytes,
        Result.Err(e) => {
            if e == core.net.TIMED_OUT {
                conn.set_timeout(100);
                error_reply(conn, 408, "Request timed out");
            } else if e == core.http.TOO_LARGE {
                error_reply(conn, 413, "Request too large");
            } else {
                error_reply(conn, 400, "Invalid request body");
            }
            return false;
        },
    };
    let body = match decode(data) {
        Result.Ok(doc) => doc,
        Result.Err(_) => { error_reply(conn, 400, "Invalid JSON"); return false; },
    };
    let field = match body.get(String.new("value")) {
        Result.Ok(v) => v,
        Result.Err(_) => { error_reply(conn, 400, "Missing value"); return false; },
    };
    match field.as_i64() {
        Result.Ok(n) => { value.store(n); },
        Result.Err(_) => { error_reply(conn, 400, "Expected an integer"); return false; },
    };
    return true;
}

class Counter: Handler {
    value: AtomicI64
    allow_shutdown: bool

    new(allow_shutdown: bool) {
        self.value = AtomicI64.new(0);
        self.allow_shutdown = allow_shutdown;
    }

    pub fn handle(self, var conn: Connection, head: Head): async bool {
        let path = match head.path() {
            Result.Ok(p) => p,
            Result.Err(_) => { error_reply(conn, 400, "Invalid path"); return true; },
        };
        if self.allow_shutdown && path.equals(String.new("/shutdown")) && head.method.equals(String.new("POST")) {
            conn.reply(204, Headers.new(), core.io.buffer(0));
            return false;
        }
        if !path.equals(String.new("/counter")) {
            error_reply(conn, 404, "Not found");
            return true;
        }
        if head.method.equals(String.new("DELETE")) {
            self.value.store(0);
            conn.reply(204, Headers.new(), core.io.buffer(0));
            return true;
        }
        if head.method.equals(String.new("PUT")) {
            if !update(conn, self.value) { return true; }
        } else if !head.method.equals(String.new("GET")) && !head.method.equals(String.new("HEAD")) {
            var headers = Headers.new();
            headers.add(String.new("Allow"), String.new("GET, HEAD, PUT, DELETE"));
            conn.reply(405, headers, core.io.buffer(0));
            return true;
        }
        var body = object();
        body.put(String.new("value"), integer(self.value.load()));
        conn.reply_json(200, body);
        return true;
    }
}

fn main(): async i32 {
    let args = match core.env.args() {
        Result.Ok(v) => v,
        Result.Err(_) => { return 1; },
    };
    let shutdown = args.len() == 2 && args.at(1).equals(String.new("--allow-shutdown"));
    let listener = match listen_at(Address.new(4, String.new("127.0.0.1"), 0)) {
        Result.Ok(l) => l,
        Result.Err(_) => { return 2; },
    };
    let address = match listener.local_addr() {
        Result.Ok(a) => a,
        Result.Err(_) => { return 3; },
    };
    let server = Server.new(listener, Counter.new(shutdown));
    var port = String.new(core.strconv.format_u64(address.port as u64));
    port.append("\n");
    core.io.stdout().write_text(port);
    return match server.serve(4, 2000) {
        Result.Ok(_) => 0,
        Result.Err(_) => 4,
    };
}
