// Both the sum and the final loop index are observable in this consumer.
fn words(input: Array<u16>): u64 {
    var i: usize = 0;
    var total: u64 = 0;
    while i < input.len() {
        total += input.at(i) as u64;
        i += 1;
    }
    return 7 + total + (i as u64);
}

// The largest u16 reaches the u32 sum limit at exactly 65,537 words.
pub extern "C" fn folded(data: Array<u8>): u64 {
    var items: Array<u16> = [];
    while items.len() < data.len() { items.push(65535); }
    return words(items);
}
