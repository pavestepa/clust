// The caller supplies raw bytes. Only Clust constructs and owns the arrays.
fn window(input: Array<u16>, base: usize): u64 {
    var i: usize = 0;
    var total: u64 = 0;
    while i + base + 2 <= input.len() {
        total += input.at(base + i) as u64;
        total += input.at(1 + (i + base)) as u64;
        i += 2;
    }
    return total;
}

fn gather(input: Array<u16>): u64 {
    var scratch: Array<u16> = [];
    var i: usize = 0;
    var total: u64 = 0;
    while i < input.len() {
        scratch.push(1);
        total += input.at(i) as u64;
        total += scratch.at(0) as u64;
        i += 1;
    }
    return total;
}

fn words(input: Array<u16>): u64 {
    var i: usize = 0;
    var total: u64 = 0;
    while i < input.len() {
        total += input.at(i) as u64;
        i += 1;
    }
    return total;
}

pub extern "C" fn study(data: Array<u8>): u64 {
    var input: Array<u16> = [];
    var i: usize = 0;
    while i < data.len() {
        input.push(((data.at(i) as u32) * 257) as u16);
        i += 1;
    }
    return window(input, 3) + 2 * gather(input) + 5 * words(input);
}
