use core.bytes.appendZeros;

// Repeated observations of a private table, including overwritten keys.
fn sumRows(rows: Array<u8>): u64 {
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
    appendZeros(rows, 4096);
    var result: u64 = 0;
    var i: usize = 0;
    while i + 3 <= data.len() {
        let key = (data.at(i) as usize) + ((data.at(i + 1) as usize) & 15) * 256;
        rows.set(key, data.at(i + 2) + 0);
        result += sumRows(rows);
        i += 3;
    }
    return result;
}
