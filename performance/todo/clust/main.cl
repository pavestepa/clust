use core.bytes.{append_range, append_zeros, copy_range};
use core.http.{matches_at, append_text, append_number, body_length_prefix, find_byte, decimal, response_head};
use core.json.{member, string_end, object_end};

#[link("transport")]
extern "C" fn read_through(var bytes: Array<u8>, delimiter: u32): i32;
#[link("transport")]
extern "C" fn read_exact(var bytes: Array<u8>): i32;
#[link("transport")]
extern "C" fn send_bytes(bytes: Array<u8>): i32;
#[link("transport")]
extern "C" fn finish_reply(close: i32): i32;

// A record holds the encoded title length, done flag and JSON string token.
// IDs increase monotonically. A zero length is a deleted record.
fn emit_todo(rows: Array<u8>, id: usize, var out: Array<u8>) {
    let base = (id - 1) * 128;
    append_text(out, "{\"id\":");
    append_number(out, id);
    append_text(out, ",\"title\":");
    let n = rows.at(base) as usize;
    append_range(out, rows, base + 2, n);
    if rows.at(base + 1) == 1 { append_text(out, ",\"done\":true}"); }
    else { append_text(out, ",\"done\":false}"); }
}

fn route(head: Array<u8>, body: Array<u8>, var rows: Array<u8>, var out: Array<u8>): usize {
    let count = rows.len() / 128;
    let get = matches_at(head, 0, "GET ");
    let post = matches_at(head, 0, "POST ");
    let patch = matches_at(head, 0, "PATCH ");
    let remove = matches_at(head, 0, "DELETE ");
    if !get && !post && !patch && !remove { return 400; }
    let path = find_byte(head, 0, 32) + 1;
    let end = find_byte(head, path, 32);
    if !matches_at(head, end, " HTTP/1.1\r\n") { return 400; }
    if !matches_at(head, path, "/todos") { return 404; }
    var id: usize = 0;
    if end == path + 6 {
        if get {
            out.push(91);
            var j: usize = 1;
            while j <= count {
                if rows.at((j - 1) * 128) != 0 {
                    if out.len() > 1 { out.push(44); }
                    emit_todo(rows, j, out);
                }
                j += 1;
            }
            out.push(93);
            return 200;
        }
        if !post { return 404; }
        if count == 4096 { return 409; }
        id = count + 1;
    } else {
        if post || !matches_at(head, path + 6, "/") { return 404; }
        id = decimal(head, path + 7, end, 4096);
        if id == 0 || id > count || rows.at((id - 1) * 128) == 0 { return 404; }
    }
    let base = (id - 1) * 128;
    if remove {
        rows.set(base, 0);
        append_text(out, "null");
        return 200;
    }
    if post || patch {
        let start = member(body, "title");
        if start != 0 {
            let stop = string_end(body, start);
            if stop <= start + 2 || stop - start > 126 || !object_end(body, stop) { return 400; }
            if post {
                append_zeros(rows, 128);
            }
            rows.set(base, (stop - start) as u8);
            copy_range(rows, base + 2, body, start, stop - start);
        } else {
            if post { return 400; }
            let flag = member(body, "done");
            if flag == 0 { return 400; }
            if matches_at(body, flag, "true") && object_end(body, flag + 4) { rows.set(base + 1, 1); }
            else if matches_at(body, flag, "false") && object_end(body, flag + 5) { rows.set(base + 1, 0); }
            else { return 400; }
        }
    }
    emit_todo(rows, id, out);
    if post { return 201; }
    return 200;
}

fn read_header(var head: Array<u8>): i32 {
    // Big-endian bytes of the HTTP header terminator.
    unsafe* { return read_through(head, 218762506); }
}

fn main(): i32 {
    var rows: Array<u8> = [];
    var head: Array<u8> = [];
    var body: Array<u8> = [];
    var out: Array<u8> = [];
    var reply: Array<u8> = [];
    head.reserve(8192);
    append_zeros(head, 8192);
    while true {
        out.clear();
        reply.clear();
        var count = read_header(head);
        while count == -2 { count = read_header(head); }
        if count <= 0 { return 0; }
        let size = body_length_prefix(head, count as usize, 1024);
        var status: usize = 400;
        var close: i32 = 1;
        if size <= 1024 {
            body.clear();
            append_zeros(body, size);
            var result: i32 = 0;
            unsafe* { result = read_exact(body); }
            if result == 0 {
                status = route(head, body, rows, out);
                close = 0;
            }
        }
        if status >= 400 { append_text(out, "{\"error\":true}"); }
        response_head(reply, status, out.len());
        unsafe* { send_bytes(reply); send_bytes(out); }
        unsafe* { if finish_reply(close) != 0 { return 1; } }
    }
    return 0;
}
