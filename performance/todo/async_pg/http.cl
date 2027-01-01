// The native host passes one bounded HTTP/1.1 header or one complete body.
// No borrowed memory survives the return to the Clust continuation driver.
extern "C" fn set_request(ctx: i64, id: i32, size: i32): i32;

fn parse_head(ctx: i64, data: Array<u8>): i32 {
    let n = body_length_prefix(data, data.len(), 1024);
    if n > 1024 { return 0; }
    var method: i32 = 0;
    if matches_at(data, 0, "GET ") { method = 1; }
    else if matches_at(data, 0, "POST ") { method = 2; }
    else if matches_at(data, 0, "PATCH ") { method = 3; }
    else if matches_at(data, 0, "DELETE ") { method = 4; }
    else { return 0; }
    let path = find_byte(data, 0, 32) + 1;
    if !matches_at(data, path, "/todos/") { return 0; }
    let end = find_byte(data, path, 32);
    if !matches_at(data, end, " HTTP/1.1\r\n") { return 0; }
    let id = decimal(data, path + 7, end, 999999999);
    if id == 0 || id > 999999999 { return 0; }
    if (method == 1 || method == 4) && n > 0 { return 0; }
    unsafe* { set_request(ctx, id as i32, n as i32); }
    return method;
}

// The send owns the stream through completion. Only an empty prefix
// permits one immediate receive without parsing a queued request.
pub extern "C" fn todo_http_resume(pending: i32, status: i32): i32 {
    if pending!=0 { return 0; }
    if status==400 { return 0; }
    return 1;
}

pub extern "C" fn todo_http(ctx: i64, status: i32, id: i32, done: i32, n: i32): i32 {
    var data: Array<u8> = [];
    data.reserve(n as usize);
    append_zeros(data, n as usize);
    unsafe* { read_input(ctx, data); }
    if status == 0 { return parse_head(ctx, data); }
    var body: Array<u8> = [];
    body.reserve(2 * (n as usize) + 64);
    if status >= 400 { append_text(body, "{\"error\":true}"); }
    else if id == 0 { append_text(body, "null"); }
    else { encode(data, id, done, body); }
    var head: Array<u8> = [];
    head.reserve(128);
    response_head(head, status as usize, body.len());
    unsafe* { write_output(ctx, head); write_output(ctx, body); }
    return 1;
}
