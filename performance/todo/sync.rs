//! Synchronous Rust control sharing Clust's buffered transport and Axum's store.
//! The benchmark driver supplies the locked httparse and Serde crates.
mod domain;
use std::io::Write;

extern "C" {
    fn read_through(dst: *mut u8, size: usize, delimiter: u32) -> i32;
    fn read_exact(dst: *mut u8, size: usize) -> i32;
    fn send_bytes(src: *const u8, size: usize) -> i32;
    fn finish_reply(stop: i32) -> i32;
}

fn request(head: &[u8]) -> Option<(&str, &str, usize)> {
    // httparse accepts a bare LF. Match the benchmark's strict CRLF profile.
    if memchr::memchr_iter(b'\n', head).any(|i| i == 0 || head[i - 1] != b'\r') {
        return None;
    }
    let mut headers = [httparse::EMPTY_HEADER; 64];
    let mut req = httparse::Request::new(&mut headers);
    if req.parse(head).ok()? != httparse::Status::Complete(head.len()) || req.version != Some(1) {
        return None;
    }
    let mut host = false;
    let mut length = None;
    for h in req.headers.iter() {
        if h.name.eq_ignore_ascii_case("host") {
            if host || h.value.is_empty() {
                return None;
            }
            host = true;
        } else if h.name.eq_ignore_ascii_case("content-length") {
            if length.is_some() || !h.value.iter().all(u8::is_ascii_digit) {
                return None;
            }
            length = Some(std::str::from_utf8(h.value).ok()?.parse::<usize>().ok()?);
        } else if h.name.eq_ignore_ascii_case("transfer-encoding") {
            return None;
        }
    }
    let size = length.unwrap_or_default();
    (host && size <= 1024).then_some((req.method?, req.path?, size))
}

fn route(
    store: &mut domain::Store,
    method: &str,
    path: &str,
    body: &[u8],
    out: &mut Vec<u8>,
) -> Result<u16, u16> {
    match (method, path) {
        ("GET", "/todos") => serde_json::to_writer(out, &store.list()).unwrap(),
        ("POST", "/todos") => {
            serde_json::to_writer(out, store.create(body)?).unwrap();
            return Ok(201);
        }
        ("GET" | "PATCH" | "DELETE", _) => {
            let id = path
                .strip_prefix("/todos/")
                .and_then(|n| n.parse().ok())
                .ok_or(404u16)?;
            serde_json::to_writer(out, &store.item(id, method, body)?).unwrap();
        }
        _ => return Err(404),
    }
    Ok(200)
}

fn main() {
    let mut store = domain::Store::default();
    let mut head = [0; 8192];
    let mut body = [0; 1024];
    let mut out = Vec::new();
    let mut reply = Vec::new();
    loop {
        // SAFETY: transport.c synchronously fills at most the supplied span.
        let n = unsafe { read_through(head.as_mut_ptr(), head.len(), 0x0d0a0d0a) };
        if n == -2 {
            continue;
        }
        if n <= 0 {
            break;
        }
        out.clear();
        reply.clear();
        let mut stop = 1;
        let result = match request(&head[..n as usize]) {
            Some((method, path, size)) => {
                // SAFETY: request bounds size by the length of body.
                if unsafe { read_exact(body.as_mut_ptr(), size) } == 0 {
                    stop = 0;
                    route(&mut store, method, path, &body[..size], &mut out)
                } else {
                    Err(400)
                }
            }
            None => Err(400),
        };
        let status = result.unwrap_or_else(|code| {
            out.extend_from_slice(br#"{"error":true}"#);
            code
        });
        let reason = match status {
            200 => "OK",
            201 => "Created",
            404 => "Not Found",
            409 => "Conflict",
            _ => "Bad Request",
        };
        write!(reply, "HTTP/1.1 {status} {reason}\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n", out.len()).unwrap();
        // SAFETY: both slices stay live for the duration of synchronous copying.
        unsafe {
            send_bytes(reply.as_ptr(), reply.len());
            send_bytes(out.as_ptr(), out.len());
            if finish_reply(stop) != 0 {
                std::process::exit(1);
            }
        }
    }
}
