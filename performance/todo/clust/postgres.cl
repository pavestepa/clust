// The harness substitutes this router into main.cl for the PostgreSQL run.
extern "C" fn queryTodo(action: i32, id: i32, body: Array<u8>, var reply: Array<u8>): i32;

fn route(head: Array<u8>, body: Array<u8>, var rows: Array<u8>, var out: Array<u8>): usize {
    let get = matchesAt(head, 0, "GET ");
    let post = matchesAt(head, 0, "POST ");
    let patch = matchesAt(head, 0, "PATCH ");
    let remove = matchesAt(head, 0, "DELETE ");
    let path = findByte(head, 0, 32) + 1;
    let end = findByte(head, path, 32);
    if !matchesAt(head, end, " HTTP/1.1\r\n") { return 400; }
    if !matchesAt(head, path, "/todos") { return 404; }
    var id: usize = 0;
    var action: i32 = 1;
    if end == path + 6 {
        if post { action = 2; }
        else if !get { return 404; }
    } else {
        if post || !matchesAt(head, path + 6, "/") { return 404; }
        id = decimal(head, path + 7, end, 4096);
        if id == 0 || id > 4096 { return 404; }
        if remove { action = 6; }
        else if get { action = 3; }
        else if !patch { return 404; }
    }
    if post || patch {
        let start = member(body, "title");
        if start != 0 {
            let stop = stringEnd(body, start);
            if stop <= start + 2 || stop - start > 126 || !objectEnd(body, stop) { return 400; }
            if patch { action = 4; }
        } else {
            if post { return 400; }
            let flag = member(body, "done");
            if flag == 0 { return 400; }
            if !(matchesAt(body, flag, "true") && objectEnd(body, flag + 4)) && !(matchesAt(body, flag, "false") && objectEnd(body, flag + 5)) { return 400; }
            action = 5;
        }
    }
    if rows.len() == 0 {
        rows.reserve(1048576);
        appendZeros(rows, 1048576);
    }
    var n: i32 = 0;
    unsafe* { n = queryTodo(action, id as i32, body, rows); }
    if n == 0 { return 404; }
    appendRange(out, rows, 0, n as usize);
    if post { return 201; }
    return 200;
}
