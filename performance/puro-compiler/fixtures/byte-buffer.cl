// The source reader needs initialized bytes and byte offsets.
extern "C" fn getchar(): i32;

fn read_source(): Array<u8> {
    var bytes: Array<u8> = [];
    while true {
        var next: i32 = 0;
        unsafe* { next = getchar(); }
        if next < 0 { break; }
        bytes.push(next as u8);
    }
    return bytes;
}

fn count_lines(source: Array<u8>): usize {
    var starts: Array<usize> = [0];
    var index: usize = 0;
    while index < source.len() {
        let byte = source[index];
        index += 1;
        if byte == 13 {
            if index < source.len() && source[index] == 10 { index += 1; }
            starts.push(index);
        } else if byte == 10 {
            starts.push(index);
        }
    }
    return starts.len();
}

fn main(): i32 {
    let source = read_source();
    println(source.len());
    println(count_lines(source));
    return 0;
}
