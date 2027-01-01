use crate::host;
use serde_json::Value;
use std::cell::RefCell;
use std::io::{self, BufReader, Read, Write};

thread_local! {
    static INPUT: RefCell<BufReader<io::Stdin>> = RefCell::new(BufReader::new(io::stdin()));
}

unsafe extern "C" {
    fn clust_read_length() -> i64;
}

#[no_mangle]
extern "C" fn lsp_byte() -> i32 {
    let mut byte = [0];
    INPUT.with_borrow_mut(|r| r.read_exact(&mut byte).map_or(-1, |_| byte[0].into()))
}

pub fn read() -> Option<Value> {
    // SAFETY: the linked reader only calls lsp_byte on the current thread.
    let len = usize::try_from(unsafe { clust_read_length() }).ok()?;
    let mut bytes = vec![0; len];
    INPUT.with_borrow_mut(|r| r.read_exact(&mut bytes)).ok()?;
    serde_json::from_slice(&bytes).ok()
}

#[no_mangle]
extern "C" fn lsp_encode(id: i32) -> i64 {
    host(|h| {
        h.encoded.clear();
        if serde_json::to_writer(&mut h.encoded, &h.values[id as usize]).is_err() {
            h.failed = true;
        }
        h.encoded.len() as i64
    })
}

#[no_mangle]
unsafe extern "C" fn lsp_write(data: *const u8, len: usize) {
    // SAFETY: framing.send lends a nonempty header until write_all returns.
    let header = unsafe { std::slice::from_raw_parts(data, len) };
    host(|h| {
        let mut out = io::stdout().lock();
        if !h.failed {
            h.failed = out
                .write_all(header)
                .and_then(|_| out.write_all(&h.encoded))
                .and_then(|_| out.flush())
                .is_err();
        }
    });
}
