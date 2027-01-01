use core.http.{Server, Handler, Connection, Head, Headers, CHUNKED};
use core.result.{Result, is_err, is_ok, unwrap_or};
use core.net.{Address, listen_at};
use core.string.String;
use core.url.Url;

class Echo: Handler {
    new() {}

    pub fn handle(self, var conn: Connection, head: Head): async bool {
        if head.method.equals(String.new("GET")) {
            conn.reply_json(200, core.json.integer(17));
            return true;
        }
        assert(head.method.equals(String.new("POST")));
        assert(head.length == CHUNKED);
        assert(head.target.equals(String.new("/a%2Fb?x=1&x=2")));
        assert(head.headers.count("X-Test") == 2);
        let query = match head.query() {
            Result.Ok(q) => q,
            Result.Err(_) => { return false; },
        };
        assert(query.len() == 2 && query.value(1).equals(String.new("2")));
        assert(is_ok(conn.begin_response(201, Headers.new(), CHUNKED)));
        var buf = core.io.buffer(3);
        while true {
            let n = match conn.read_body(buf) {
                Result.Ok(size) => size,
                Result.Err(_) => { return false; },
            };
            if n == 0 { break; }
            var part: Array<u8> = [];
            core.bytes.append_range(part, buf, 0, n);
            assert(is_ok(conn.write_body(part)));
        }
        assert(is_ok(conn.finish()));
        assert(is_err(conn.finish()));
        return true;
    }
}

fn run_server(server: Server): async i32 {
    return match server.serve(3, 4000) {
        Result.Ok(_) => 0,
        Result.Err(e) => e,
    };
}

fn exchange(url: Url, trust: String): async i32 {
    let conn = match core.http.open(url, 4000, trust) {
        Result.Ok(c) => c,
        Result.Err(e) => { return e; },
    };
    var conn;
    var fields = Headers.new();
    fields.add(String.new("X-Test"), String.new("first"));
    fields.add(String.new("x-test"), String.new("second"));
    assert(is_ok(conn.begin_request("POST", url, fields, CHUNKED)));
    let first: Array<u8> = [1, 2, 3, 4, 5];
    let last: Array<u8> = [6, 7];
    assert(is_ok(conn.write_body(first)));
    assert(is_ok(conn.write_body(last)));
    assert(is_ok(conn.finish()));
    let response = match conn.read_response() {
        Result.Ok(h) => h,
        Result.Err(e) => { return e; },
    };
    assert(response.status == 201 && response.length == CHUNKED);
    var buf = core.io.buffer(2);
    var next: u8 = 1;
    while true {
        let n = match conn.read_body(buf) {
            Result.Ok(size) => size,
            Result.Err(e) => { return e; },
        };
        if n == 0 { break; }
        var i: usize = 0;
        while i < n {
            assert(buf.at(i) == next);
            next += 1;
            i += 1;
        }
    }
    assert(next == 8);
    let response = match core.http.request("GET", url, Headers.new(), core.io.buffer(0), 2, 4000, trust) {
        Result.Ok(r) => r,
        Result.Err(e) => { return e; },
    };
    let number = match response.json() {
        Result.Ok(v) => v,
        Result.Err(e) => { return e; },
    };
    assert(unwrap_or(number.as_i64(), 0) == 17);
    return 0;
}

fn client(url: Url, bound: Address, trust: String, secure: bool): async i32 {
    if secure {
        let wrong = core.tls.connect(bound.host, bound.port, trust, 4000);
        match wrong {
            Result.Ok(_) => { assert(false); },
            Result.Err(e) => { assert(e == core.net.TLS_ERROR); },
        };
        assert(is_err(core.tls.connect(url.host, bound.port, String.new("missing.pem"), 4000)));
    } else {
        assert(is_err(core.http.get(url, 1, 4000)));
    }
    return exchange(url, trust);
}

fn test(secure: bool): async i32 {
    let listener = match listen_at(Address.new(4, String.new("127.0.0.1"), 0)) {
        Result.Ok(l) => l,
        Result.Err(e) => { return e; },
    };
    let bound = match listener.local_addr() {
        Result.Ok(a) => a,
        Result.Err(e) => { return e; },
    };
    var server = Server.new(listener, Echo.new());
    if secure { server.enable_tls("cert.pem", "key.pem"); }
    let url = Url.new(secure, String.new("localhost"), bound.port, String.new("/a%2Fb?x=1&x=2"), String.new("fragment"));
    let trust = String.new("cert.pem");
    let worker = spawn(run_server(server));
    let status = client(url, bound, trust, secure);
    server.stop();
    let rc = worker.join();
    assert(rc == 0);
    assert(is_err(server.serve(1, 50)));
    return status;
}

fn main(): async i32 {
    let args = match core.env.args() {
        Result.Ok(list) => list,
        Result.Err(_) => { return 1; },
    };
    return test(args.len() > 1);
}
