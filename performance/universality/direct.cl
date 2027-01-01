// Alternate source for ClustLog only. Once a line matches, jump to its end.
// ERROR cannot contain LF, so it is safe to search the whole remaining range.
pub extern "C" fn logs(data: Array<u8>): u64 {
    var count: u64 = 0;
    var start: usize = 0;
    while start < data.len() {
        let i = locate(data, start, 69);
        if i == data.len() { break; }
        if match_text(data, i, "ERROR") {
            count += 1;
            start = locate(data, i + 5, 10) + 1;
        } else {
            start = i + 1;
        }
    }
    return count;
}
