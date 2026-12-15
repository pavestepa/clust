extern "C" fn getchar(): i32;

// Levenshtein distance on two deterministic byte sequences, one rolling row.
fn main(): i32 {
    var control = 0;
    unsafe* { control = getchar(); }
    let n: usize = if control == 0 { 0 } else { if control == 1 { 113 } else { 4800 } };
    let m = n + 17;
    var pattern: Array<u8> = [];
    var row: Array<u32> = [];
    pattern.reserve(m);
    row.reserve(m + 1);
    row.push(0);
    var i: usize = 0;
    while i < m {
        pattern.push(((i * i + 13 * i + 17) % 97) as u8);
        row.push((i + 1) as u32);
        i += 1;
    }
    i = 0;
    while i < n {
        let c = ((i * i + i * 5 + 2) % 89) as u8;
        var diagonal = i as u32;
        var left = diagonal + 1;
        row.set(0, left);
        var j: usize = 0;
        while j < m {
            let up = row.at(j + 1) + 0;
            let subst = if c == pattern.at(j) { diagonal } else { diagonal + 1 };
            let gap = if up < left { up + 1 } else { left + 1 };
            left = if subst < gap { subst } else { gap };
            row.set(j + 1, left);
            diagonal = up;
            j += 1;
        }
        i += 1;
    }
    println(row.at(m) + 0);
    return 0;
}
