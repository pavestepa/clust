// The caller supplies one validated immutable range that outlives each call.
macro_rules! kernel {
    ($name:ident, $data:ident, $body:block) => {
        #[no_mangle]
        pub unsafe extern "C" fn $name(ptr: *const u8, len: usize) -> u64 {
            let $data = unsafe { std::slice::from_raw_parts(ptr, len) };
            $body
        }
    };
}

kernel!(kv, data, {
    let mut rows = [0u8; 4096];
    let mut total = 0;
    for (i, cmd) in data.chunks_exact(4).enumerate() {
        let slot = &mut rows[(cmd[0] as usize) + (((cmd[1] & 15) as usize) << 8)];
        total += (i * 4 + 1) as u64 * u64::from(*slot);
        match cmd[2] & 3 {
            0 => *slot = cmd[3],
            1 => *slot = 0,
            _ => {}
        }
    }
    total
});

kernel!(mq, data, {
    let mut total = 0;
    let mut i = 0;
    while i + 2 <= data.len() {
        let n = usize::from(data[i + 1]);
        if i + 2 + n > data.len() {
            break;
        }
        if data[i] & 3 == 1 {
            total += ((i + 1) * (n + 1)) as u64;
            total += data[i + 2..i + 2 + n]
                .iter()
                .map(|&x| u64::from(x))
                .sum::<u64>();
        }
        i += 2 + n;
    }
    total
});

fn find(data: &[u8], byte: u8) -> Option<usize> {
    extern "C" {
        fn memchr(p: *const u8, c: i32, n: usize) -> *const u8;
    }
    // SAFETY: a non-null result lies within the same initialized range.
    unsafe {
        let ptr = memchr(data.as_ptr(), i32::from(byte), data.len());
        (!ptr.is_null()).then(|| ptr.offset_from(data.as_ptr()) as usize)
    }
}

kernel!(logs, data, {
    let mut rest = data;
    let mut total = 0;
    while rest.len() >= 5 {
        let Some(i) = find(&rest[..rest.len() - 4], b'E') else {
            break;
        };
        rest = &rest[i + 1..];
        if rest.starts_with(b"RROR") {
            total += 1;
            let Some(end) = find(rest, b'\n') else { break };
            rest = &rest[end + 1..];
        }
    }
    total
});

kernel!(world, data, {
    let n = data.len() / 2;
    let mut x = data[..n].to_vec();
    for _ in 0..32 {
        for (pos, v) in x.iter_mut().zip(&data[n..]) {
            *pos = pos.wrapping_add(*v);
        }
    }
    x.iter()
        .enumerate()
        .map(|(i, &pos)| (i + 1) as u64 * u64::from(pos))
        .sum::<u64>()
});

kernel!(graph, data, {
    let word = |i: usize| u32::from_le_bytes(data[i * 4..i * 4 + 4].try_into().unwrap()) as usize;
    let n = word(0);
    let mut seen = vec![false; n];
    let mut work = Vec::with_capacity(n);
    work.push(word(1));
    seen[work[0]] = true;
    let mut total = 0;
    let mut i = 0;
    while i < work.len() {
        let node = work[i];
        total += ((i + 1) * (node + 1)) as u64;
        for j in word(node + 2)..word(node + 3) {
            let v = word(n + 3 + j);
            if !seen[v] {
                seen[v] = true;
                work.push(v);
            }
        }
        i += 1;
    }
    total
});
