// The guard bounds the shorter input. The destination length is established
// on a different control-flow edge. Keep both additions checked.
fn paired(left: Array<u8>, right: Array<u8>, offset: usize): u64 {
    if left.len() + 1 > right.len() { return 0; }
    var i: usize = 0;
    var total: u64 = 0;
    while offset + 2 * i < left.len() {
        total += left.at(i * 2 + offset) as u64;
        total += right.at(offset + (i * 2 + 1)) as u64;
        i += 1;
    }
    return total;
}

fn zip(left: Array<u8>, right: Array<u8>): u64 {
    if left.len() != right.len() { return 0; }
    var i: usize = 0;
    var total: u64 = 0;
    while i < left.len() {
        total += right.at(i) as u64;
        i += 1;
    }
    return total;
}

pub extern "C" fn relation_study(data: Array<u8>): u64 {
    var mirror: Array<u8> = [];
    var i: usize = 0;
    while i < data.len() {
        mirror.push(data.at(i));
        i += 1;
    }
    let a = zip(data, mirror);
    mirror.push(17);
    return a + paired(data, mirror, 1);
}
