use core.bytes.{appendRange, appendZeros, copyRange};
use core.http.{matchesAt, appendText, appendNumber, bodyLengthPrefix, findByte, decimal, responseHead};
use core.json.{member, stringEnd, objectEnd};

#[link("transport")]
extern "C" fn readThrough(var bytes: Array<u8>, delimiter: u32): i32;
#[link("transport")]
extern "C" fn readExact(var bytes: Array<u8>): i32;
#[link("transport")]
extern "C" fn sendBytes(bytes: Array<u8>): i32;
#[link("transport")]
extern "C" fn finishReply(close: i32): i32;

// A record holds the encoded title length, done flag and JSON string token.
// IDs increase monotonically. A zero length is a deleted record.
fn emitTodo(rows: Array<u8>, id: usize, var out: Array<u8>) {
    let base = (id - 1) * 128;
    appendText(out, "{\"id\":");
    appendNumber(out, id);
    appendText(out, ",\"title\":");
    let n = rows.at(base) as usize;
    appendRange(out, rows, base + 2, n);
    if rows.at(base + 1) == 1 { appendText(out, ",\"done\":true}"); }
    else { appendText(out, ",\"done\":false}"); }
}

fn route(head: Array<u8>, body: Array<u8>, var rows: Array<u8>, var out: Array<u8>): usize {
    let count = rows.len() / 128;
    let get = matchesAt(head, 0, "GET ");
    let post = matchesAt(head, 0, "POST ");
    let patch = matchesAt(head, 0, "PATCH ");
    let remove = matchesAt(head, 0, "DELETE ");
    if !get && !post && !patch && !remove { return 400; }
    let path = findByte(head, 0, 32) + 1;
    let end = findByte(head, path, 32);
    if !matchesAt(head, end, " HTTP/1.1\r\n") { return 400; }
    if !matchesAt(head, path, "/todos") { return 404; }
    var id: usize = 0;
    if end == path + 6 {
        if get {
            out.push(91);
            var j: usize = 1;
            while j <= count {
                if rows.at((j - 1) * 128) != 0 {
                    if out.len() > 1 { out.push(44); }
                    emitTodo(rows, j, out);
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
        if post || !matchesAt(head, path + 6, "/") { return 404; }
        id = decimal(head, path + 7, end, 4096);
        if id == 0 || id > count || rows.at((id - 1) * 128) == 0 { return 404; }
    }
    let base = (id - 1) * 128;
    if remove {
        rows.set(base, 0);
        appendText(out, "null");
        return 200;
    }
    if post || patch {
        let start = member(body, "title");
        if start != 0 {
            let stop = stringEnd(body, start);
            if stop <= start + 2 || stop - start > 126 || !objectEnd(body, stop) { return 400; }
            if post {
                appendZeros(rows, 128);
            }
            rows.set(base, (stop - start) as u8);
            copyRange(rows, base + 2, body, start, stop - start);
        } else {
            if post { return 400; }
            let flag = member(body, "done");
            if flag == 0 { return 400; }
            if matchesAt(body, flag, "true") && objectEnd(body, flag + 4) { rows.set(base + 1, 1); }
            else if matchesAt(body, flag, "false") && objectEnd(body, flag + 5) { rows.set(base + 1, 0); }
            else { return 400; }
        }
    }
    emitTodo(rows, id, out);
    if post { return 201; }
    return 200;
}

fn readHeader(var head: Array<u8>): i32 {
    // Big-endian bytes of the HTTP header terminator.
    unsafe* { return readThrough(head, 218762506); }
}

fn main(): i32 {
    var rows: Array<u8> = [];
    var head: Array<u8> = [];
    var body: Array<u8> = [];
    var out: Array<u8> = [];
    var reply: Array<u8> = [];
    head.reserve(8192);
    appendZeros(head, 8192);
    while true {
        out.clear();
        reply.clear();
        var count = readHeader(head);
        while count == -2 { count = readHeader(head); }
        if count <= 0 { return 0; }
        let size = bodyLengthPrefix(head, count as usize, 1024);
        var status: usize = 400;
        var close: i32 = 1;
        if size <= 1024 {
            body.clear();
            appendZeros(body, size);
            var result: i32 = 0;
            unsafe* { result = readExact(body); }
            if result == 0 {
                status = route(head, body, rows, out);
                close = 0;
            }
        }
        if status >= 400 { appendText(out, "{\"error\":true}"); }
        responseHead(reply, status, out.len());
        unsafe* { sendBytes(reply); sendBytes(out); }
        unsafe* { if finishReply(close) != 0 { return 1; } }
    }
    return 0;
}
