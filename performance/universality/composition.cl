// Two independent typed reductions with an observable decision in between.
// The second result includes the final cursor of the first loop.
fn both(input: Array<u16>): u64 {
    var i: usize = 0;
    var left: u64 = 0;
    while i < input.len() {
        left += input.at(i) as u64;
        i += 1;
    }
    if left == 17 { return 61; }
    var j: usize = 0;
    var right: u64 = 0;
    while j < input.len() {
        right += input.at(j) as u64;
        j += 1;
    }
    return left + 2 * right + (i as u64) + (j as u64);
}

pub extern "C" fn folded(data: Array<u8>): u64 {
    var items: Array<u16> = [];
    var k: usize = 0;
    while k < data.len() {
        items.push(data.at(k) as u16);
        k += 1;
    }
    return both(items);
}
