// Both paths initialize the bias before a common reduction. The singleton
// exits without running the reduction. The terminal index stays observable.
fn words(input: Array<u16>): u64 {
    if input.len() == 1 { return 61; }
    var bias: u64 = 7;
    if input.len() > 5 { bias = 12; }
    var i: usize = 0;
    var total: u64 = 0;
    while i < input.len() {
        total += input.at(i) as u64;
        i += 1;
    }
    return bias + total + (i as u64);
}

pub extern "C" fn folded(data: Array<u8>): u64 {
    var items: Array<u16> = [];
    while items.len() < data.len() { items.push(65535); }
    return words(items);
}
