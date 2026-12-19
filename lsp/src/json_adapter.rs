//! Event-local JSON values. Handle zero always means null. Object fields
//! and array elements are copied so no parent retains a temporary handle.
use crate::host;
use serde_json::{json, Value};

#[no_mangle]
extern "C" fn lsp_mark() -> i32 {
    host(|h| h.values.len() as i32)
}
#[no_mangle]
extern "C" fn lsp_release(mark: i32) {
    host(|h| h.values.truncate(mark.max(1) as usize))
}

#[no_mangle]
unsafe extern "C" fn lsp_literal(data: *const u8, len: usize) -> i32 {
    // SAFETY: the Clust Array<u8> ABI lends its contiguous bytes for this call.
    let bytes = if len == 0 {
        &[]
    } else {
        unsafe { std::slice::from_raw_parts(data, len) }
    };
    host(|h| h.save(Value::String(String::from_utf8_lossy(bytes).into_owned())))
}
#[no_mangle]
extern "C" fn lsp_number(n: i64) -> i32 {
    host(|h| h.save(json!(n)))
}
#[no_mangle]
extern "C" fn lsp_parse(id: i32) -> i32 {
    host(|h| h.save(serde_json::from_str(h.value(id).as_str().unwrap_or("")).unwrap_or_default()))
}
#[no_mangle]
extern "C" fn lsp_field(id: i32, key: i32) -> i32 {
    host(|h| h.save(h.value(id)[h.value(key).as_str().unwrap_or("")].clone()))
}
#[no_mangle]
extern "C" fn lsp_put(id: i32, key: i32, v: i32) {
    host(|h| {
        let k = h.value(key).as_str().unwrap_or("").to_owned();
        let value = h.value(v).clone();
        h.values[id as usize][k] = value;
    })
}
#[no_mangle]
extern "C" fn lsp_equal(a: i32, b: i32) -> i32 {
    host(|h| i32::from(h.value(a) == h.value(b)))
}
#[no_mangle]
extern "C" fn lsp_push(id: i32, v: i32) {
    host(|h| {
        let value = h.value(v).clone();
        if let Some(array) = h.values[id as usize].as_array_mut() {
            array.push(value);
        }
    })
}
#[no_mangle]
extern "C" fn lsp_concat(a: i32, b: i32) -> i32 {
    host(|h| {
        h.save(Value::String(format!(
            "{}{}",
            h.value(a).as_str().unwrap_or(""),
            h.value(b).as_str().unwrap_or("")
        )))
    })
}
#[no_mangle]
extern "C" fn lsp_repeat(s: i32, n: i32) -> i32 {
    host(|h| {
        h.save(Value::String(
            h.value(s).as_str().unwrap_or("").repeat(n.max(0) as usize),
        ))
    })
}
#[no_mangle]
extern "C" fn lsp_int(id: i32) -> i32 {
    host(|h| h.value(id).as_i64().unwrap_or_default() as i32)
}
#[no_mangle]
extern "C" fn lsp_size(id: i32) -> i32 {
    host(|h| h.value(id).as_array().map_or(0, |a| a.len() as i32))
}
#[no_mangle]
extern "C" fn lsp_item(id: i32, i: i32) -> i32 {
    host(|h| h.save(h.value(id)[i as usize].clone()))
}
