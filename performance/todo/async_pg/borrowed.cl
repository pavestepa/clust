// Alternate entries for synchronous, caller-owned buffers. Parsing and
// validation stay in Clust. No buffer address can cross a suspension.
extern "C" fn putWord(ctx: i64, word: u64, size: usize): i32;
extern "C" fn putRange(ctx: i64, data: Array<u8>, start: usize, size: usize): i32;

pub extern "C" fn borrowedHead(ctx: i64, data: Array<u8>): i32 {
    return parseHead(ctx, data);
}

pub extern "C" fn borrowedQuery(ctx: i64, data: Array<u8>): i32 {
    var out: Array<u8> = [];
    let code = decode(data, out);
    if code == 1 { unsafe* { writeOutput(ctx, out); } }
    return code;
}

// Pack constant byte runs into the scalar ABI. The host checks the bounds
// on every append. Input ranges are copied directly to the final buffer.
fn putText(ctx: i64, text: str) {
    var start: usize = 0;
    while start < str_byte_len(text) {
        var i: usize = 0;
        var word: u64 = 0;
        while i < 8 && start + i < str_byte_len(text) {
            word = word | ((str_byte_at(text, start+i) as u64) << ((i*8) as u64));
            i += 1;
        }
        unsafe* { putWord(ctx, word, i); }
        start += i;
    }
}

fn putDecimal(ctx: i64, n: usize) {
    if n >= 10 { putDecimal(ctx, n / 10); }
    unsafe* { putWord(ctx, (n % 10 + 48) as u64, 1); }
}

fn escapeByte(c: u8): bool { return c == 34 || c == 92 || c == 10; }

pub extern "C" fn borrowedResponse(ctx: i64, status: i32, id: i32, done: i32, title: Array<u8>): i32 {
    var size: usize = 4;
    if status >= 400 { size = 14; }
    else if id != 0 {
        size = str_byte_len("{\"id\":") + str_byte_len(",\"title\":\"") + title.len();
        if done == 1 { size += str_byte_len("\",\"done\":true}"); }
        else { size += str_byte_len("\",\"done\":false}"); }
        var x = id as usize;
        while x > 0 { x = x / 10; size += 1; }
        var i: usize = 0;
        while i < title.len() {
            if escapeByte(title.at(i) + 0) { size += 1; }
            i += 1;
        }
    }
    if status == 200 { putText(ctx, "HTTP/1.1 200 OK"); }
    else if status == 201 { putText(ctx, "HTTP/1.1 201 Created"); }
    else if status == 404 { putText(ctx, "HTTP/1.1 404 Not Found"); }
    else { assert(status == 400); putText(ctx, "HTTP/1.1 400 Bad Request"); }
    putText(ctx, "\r\nContent-Type: application/json\r\nContent-Length: ");
    putDecimal(ctx, size);
    putText(ctx, "\r\n\r\n");
    if status >= 400 { putText(ctx, "{\"error\":true}"); }
    else if id == 0 { putText(ctx, "null"); }
    else {
        putText(ctx, "{\"id\":");
        putDecimal(ctx, id as usize);
        putText(ctx, ",\"title\":\"");
        var start: usize = 0;
        var i: usize = 0;
        while i < title.len() {
            let c = title.at(i) + 0;
            if escapeByte(c) {
                let b = if c == 10 { 110 } else { c as i32 };
                unsafe* {
                    putRange(ctx, title, start, i - start);
                    putWord(ctx, (b as u64) * 256 + 92, 2);
                }
                start = i + 1;
            }
            i += 1;
        }
        unsafe* { putRange(ctx, title, start, title.len() - start); }
        if done == 1 { putText(ctx, "\",\"done\":true}"); }
        else { putText(ctx, "\",\"done\":false}"); }
    }
    return 1;
}
