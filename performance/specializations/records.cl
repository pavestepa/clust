// Weighted checksum of a binary telemetry record. The caller frames it.
fn weight(data: Array<u8>): u64 {
    var i: usize = 0;
    var total: u64 = 0;
    while i < data.len() {
        total += ((i + 1) as u64) * (data.at(i) as u64);
        i += 1;
    }
    return total;
}

pub extern "C" fn copied_record(ctx: i64, n: usize): u64 {
    var data: Array<u8> = [];
    data.reserve(n);
    append_zeros(data, n);
    unsafe* { read_input(ctx, data); }
    return weight(data);
}
