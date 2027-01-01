// Alternate entries for synchronous, caller-owned buffers. Parsing and
// validation stay in Clust. No buffer address can cross a suspension.
extern "C" fn put_word(ctx: i64, word: u64, size: usize): i32;
extern "C" fn put_range(ctx: i64, data: Array<u8>, start: usize, size: usize): i32;

pub extern "C" fn borrowed_head(ctx: i64, data: Array<u8>): i32 {
    return parse_head(ctx, data);
}

pub extern "C" fn borrowed_query(ctx: i64, data: Array<u8>): i32 {
    var out: Array<u8> = [];
    let code = decode(data, out);
    if code == 1 { unsafe* { write_output(ctx, out); } }
    return code;
}

// Pack constant byte runs into the scalar ABI. The host checks the bounds
// on every append. Input ranges are copied directly to the final buffer.
fn put_text(ctx: i64, text: str) {
    var start: usize = 0;
    while start < str_byte_len(text) {
        var i: usize = 0;
        var word: u64 = 0;
        while i < 8 && start + i < str_byte_len(text) {
            word = word | ((str_byte_at(text, start+i) as u64) << ((i*8) as u64));
            i += 1;
        }
        unsafe* { put_word(ctx, word, i); }
        start += i;
    }
}

fn put_decimal(ctx: i64, n: usize) {
    if n >= 10 { put_decimal(ctx, n / 10); }
    unsafe* { put_word(ctx, (n % 10 + 48) as u64, 1); }
}

fn escape_byte(c: u8): bool { return c == 34 || c == 92 || c == 10; }

pub extern "C" fn borrowed_response(ctx: i64, status: i32, id: i32, done: i32, title: Array<u8>): i32 {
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
            if escape_byte(title.at(i) + 0) { size += 1; }
            i += 1;
        }
    }
    if status == 200 { put_text(ctx, "HTTP/1.1 200 OK"); }
    else if status == 201 { put_text(ctx, "HTTP/1.1 201 Created"); }
    else if status == 404 { put_text(ctx, "HTTP/1.1 404 Not Found"); }
    else { assert(status == 400); put_text(ctx, "HTTP/1.1 400 Bad Request"); }
    put_text(ctx, "\r\nContent-Type: application/json\r\nContent-Length: ");
    put_decimal(ctx, size);
    put_text(ctx, "\r\n\r\n");
    if status >= 400 { put_text(ctx, "{\"error\":true}"); }
    else if id == 0 { put_text(ctx, "null"); }
    else {
        put_text(ctx, "{\"id\":");
        put_decimal(ctx, id as usize);
        put_text(ctx, ",\"title\":\"");
        var start: usize = 0;
        var i: usize = 0;
        while i < title.len() {
            let c = title.at(i) + 0;
            if escape_byte(c) {
                let b = if c == 10 { 110 } else { c as i32 };
                unsafe* {
                    put_range(ctx, title, start, i - start);
                    put_word(ctx, (b as u64) * 256 + 92, 2);
                }
                start = i + 1;
            }
            i += 1;
        }
        unsafe* { put_range(ctx, title, start, title.len() - start); }
        if done == 1 { put_text(ctx, "\",\"done\":true}"); }
        else { put_text(ctx, "\",\"done\":false}"); }
    }
    return 1;
}
