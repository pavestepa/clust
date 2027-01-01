use core.string.String;
use core.result.{Result, is_err, is_ok, unwrap_or};
use core.json.{decode, encode, object, array, text, integer, boolean, null_value, number};
use core.url.{parse, parse_query, percent_decode, percent_encode};
use core.http.{Headers, parse_head};

fn bytes(s: str): Array<u8> { return core.utf8.encode(String.new(s)); }

fn string_ok(result: Result<String, i32>): String {
    return match result {
        Result.Ok(s) => s.clone(),
        Result.Err(_) => { assert(false); return String.new(""); },
    };
}

fn value_ok(result: Result<core.json.Value, i32>): core.json.Value {
    return match result {
        Result.Ok(v) => v.clone(),
        Result.Err(_) => { assert(false); return null_value(); },
    };
}

fn documents(): i32 {
    var values = array();
    values.push(null_value());
    values.push(boolean(true));
    values.push(integer(-42));
    let escaped = String.new("line\n\"quoted\"\\");
    values.push(text(escaped));
    var obj = object();
    obj.put(String.new("items"), values);
    let doc = match decode(encode(obj)) {
        Result.Ok(value) => value,
        Result.Err(e) => { return e; },
    };
    let field = match doc.get(String.new("items")) {
        Result.Ok(value) => value,
        Result.Err(e) => { return e; },
    };
    let list = match field.items() {
        Result.Ok(items) => items,
        Result.Err(e) => { return e; },
    };
    assert(list.len() == 4 && list.at(0).kind() == core.json.NULL);
    assert(unwrap_or(list.at(1).as_bool(), false));
    assert(unwrap_or(list.at(2).as_i64(), 0) == -42);
    assert(string_ok(list.at(3).as_text()).equals(escaped));
    let raw = bytes(" {\"a\":0,\"\\u0061\":\"\\uD83D\\uDE00\", \"n\":-0.12300e+42} ");
    let parsed = match decode(raw) {
        Result.Ok(value) => value,
        Result.Err(e) => { return e; },
    };
    let names = match parsed.keys() {
        Result.Ok(keys) => keys,
        Result.Err(e) => { return e; },
    };
    assert(names.len() == 3 && names.at(1).equals(String.new("a")));
    let last = value_ok(parsed.get(String.new("a")));
    let smile = string_ok(last.as_text());
    assert(smile.len() == 4 && smile.at(0) == 240 && smile.at(3) == 128);
    let n = value_ok(parsed.get(String.new("n")));
    assert(string_ok(n.as_number()).equals(String.new("-0.12300e+42")));
    assert(is_err(n.as_i64()));
    let min = value_ok(number(String.new("-9223372036854775808")));
    let overflow = value_ok(number(String.new("9223372036854775808")));
    assert(unwrap_or(min.as_i64(), 0) == -9223372036854775807 - 1);
    assert(is_err(overflow.as_i64()));
    assert(is_err(number(String.new("01"))));
    assert(is_err(decode(bytes("{\"ok\":1,\"other\":[true,]}"))));
    assert(is_err(decode(bytes("\"\\ud800x\""))));
    assert(is_err(decode(bytes("1e-"))));
    assert(is_err(decode(bytes("null false"))));
    let invalid: Array<u8> = [34, 192, 128, 34];
    assert(is_err(decode(invalid)));
    var nested = String.new("");
    var i: usize = 0;
    while i < 128 { nested.append("["); i += 1; }
    while i > 0 { nested.append("]"); i -= 1; }
    let deep = match decode(core.utf8.encode(nested)) {
        Result.Ok(value) => value,
        Result.Err(e) => { return e; },
    };
    assert(is_err(values.push(deep)));
    return 0;
}

fn urls(): i32 {
    let source = String.new("https://[::1]:9443/a%2Fb?x=a+b&x=%2B&empty=#fragment");
    let url = match parse(source) {
        Result.Ok(u) => u,
        Result.Err(e) => { return e; },
    };
    assert(url.secure && url.port == 9443 && url.host.equals(String.new("::1")));
    assert(url.encoded().equals(source));
    assert(string_ok(url.path()).equals(String.new("/a/b")));
    let query = match url.query() {
        Result.Ok(q) => q,
        Result.Err(e) => { return e; },
    };
    assert(query.len() == 3 && query.value(1).equals(String.new("+")));
    assert(string_ok(query.get(String.new("x"))).equals(String.new("a b")));
    assert(query.encoded().equals(String.new("x=a+b&x=%2B&empty=")));
    assert(percent_encode(String.new(" +/")).equals(String.new("%20%2B%2F")));
    assert(is_err(percent_decode(String.new("%FF"))));
    assert(is_err(parse_query(String.new("k=%1"))));
    assert(is_err(parse(String.new("http://[xyz]/"))));
    assert(is_err(parse(String.new("http://user@example.com/"))));
    assert(is_err(parse(String.new("http://a:65536/"))));
    assert(is_err(parse(String.new("http://a/a b"))));
    return 0;
}

fn framing() {
    var headers = Headers.new();
    assert(is_err(headers.add(String.new("bad key"), String.new("a"))));
    assert(is_err(headers.add(String.new("x"), String.new("a\r\nb"))));
    assert(is_ok(parse_head(bytes("GET / HTTP/1.1\r\nHost: test\r\n\r\n"), true)));
    assert(is_err(parse_head(bytes("GET / HTTP/1.1\r\n\r\n"), true)));
    assert(is_err(parse_head(bytes("GET / HTTP/1.1\r\nHost: x\r\nHost: y\r\n\r\n"), true)));
    assert(is_err(parse_head(bytes("GET / HTTP/1.1\r\nHost: x\r\n Content-Length: 1\r\n\r\n"), true)));
    assert(is_err(parse_head(bytes("HTTP/1.1 200 OK\r\nContent-Length: 1\r\ncontent-length: 1\r\n\r\n"), false)));
    assert(is_err(parse_head(bytes("HTTP/1.1 200 OK\r\nContent-Length: 3\r\nTransfer-Encoding: chunked\r\n\r\n"), false)));
    assert(is_err(parse_head(bytes("HTTP/1.1 200 OK\r\nContent-Length: 9223372036854775808\r\n\r\n"), false)));
    assert(is_err(parse_head(bytes("HTTP/1.1 204 No Content\r\nContent-Length: 1\r\n\r\n"), false)));
}

fn main(): i32 {
    assert(documents() == 0);
    assert(urls() == 0);
    framing();
    return 0;
}
