use core.bytes.append_zeros;

// Repeated observations of a private table, including overwritten keys.
fn sum_rows(rows: Array<u8>): u64 {
    var total: u64 = 0;
    var i: usize = 0;
    while i < rows.len() {
        total += rows.at(i) as u64;
        i += 1;
    }
    return total;
}

pub extern "C" fn updates(data: Array<u8>): u64 {
    var rows: Array<u8> = [];
    rows.reserve(4096);
    append_zeros(rows, 4096);
    var result: u64 = 0;
    var i: usize = 0;
    while i + 3 <= data.len() {
        let key = (data.at(i) as usize) + ((data.at(i + 1) as usize) & 15) * 256;
        rows.set(key, data.at(i + 2) + 0);
        result += sum_rows(rows);
        i += 3;
    }
    return result;
}
