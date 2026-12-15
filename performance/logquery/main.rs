//! Single-pass Rust control. The scanner uses the same libc search primitive
//! as optimized Clust. No per-record allocation or deferred alert list.
use std::io::{self, Read};

unsafe extern "C" {
    fn memchr(p: *const u8, c: i32, n: usize) -> *const u8;
}

fn locate(data: &[u8], byte: u8) -> Option<usize> {
    // SAFETY: data covers n initialized bytes. A match belongs to this slice.
    unsafe {
        let p = memchr(data.as_ptr(), i32::from(byte), data.len());
        (!p.is_null()).then(|| p.offset_from(data.as_ptr()) as usize)
    }
}

fn contains_error(mut data: &[u8]) -> bool {
    while let Some(i) = locate(data, b'E') {
        if data[i..].starts_with(b"ERROR") {
            return true;
        }
        data = &data[i + 1..];
    }
    false
}

fn decimal(data: &[u8], limit: u64) -> Option<u64> {
    if data.is_empty() {
        return None;
    }
    let mut value = 0;
    for &c in data {
        if !c.is_ascii_digit() {
            return None;
        }
        value = value * 10 + u64::from(c - b'0');
        if value > limit {
            return None;
        }
    }
    Some(value)
}

fn parse(line: &[u8]) -> Option<(usize, u64, u64, u64)> {
    if line.len() < 12 || line[7] != b'\t' {
        return None;
    }
    let id = match &line[..4] {
        b"api\t" => 0,
        b"web\t" => 1,
        b"job\t" => 2,
        _ => return None,
    };
    let status = decimal(&line[4..7], 599)?;
    if status < 100 {
        return None;
    }
    let a = 8 + locate(&line[8..], b'\t')?;
    let ms = decimal(&line[8..a], 999999)?;
    let b = a + 1 + locate(&line[a + 1..], b'\t')?;
    let size = decimal(&line[a + 1..b], 99999999)?;
    Some((id, status, ms, size))
}

fn record(row: &[u8], totals: &mut [u64; 28]) {
    if cfg!(search) {
        totals[25] += u64::from(contains_error(row));
        return;
    }
    let Some((id, status, ms, size)) = parse(row) else {
        totals[0] += 1;
        return;
    };
    let base = 1 + id * 8;
    totals[base] += 1;
    totals[base + 1] += size;
    totals[base + 2] += ms;
    totals[base + 3] += u64::from(status >= 500);
    let bin = match ms {
        0..50 => 0,
        50..200 => 1,
        200..1000 => 2,
        _ => 3,
    };
    totals[base + 4 + bin] += 1;
    if status >= 500 || ms >= 1000 {
        totals[25] += 1;
        totals[26] += ms;
        totals[27] ^= ms;
    }
}

fn main() -> io::Result<()> {
    let mut input = io::stdin().lock();
    let mut buf = vec![0; 262144];
    let mut pending = Vec::new();
    let mut totals = [0; 28];
    loop {
        let n = input.read(&mut buf)?;
        if n == 0 {
            break;
        }
        let mut rest = &buf[..n];
        while let Some(end) = locate(rest, b'\n') {
            if pending.is_empty() {
                record(&rest[..end], &mut totals);
            } else {
                pending.extend_from_slice(&rest[..end]);
                record(&pending, &mut totals);
                pending.clear();
            }
            rest = &rest[end + 1..];
        }
        pending.extend_from_slice(rest);
    }
    if !pending.is_empty() {
        record(&pending, &mut totals);
    }
    if cfg!(search) {
        println!("{}", totals[25]);
    } else {
        for value in totals {
            println!("{value}");
        }
    }
    Ok(())
}
