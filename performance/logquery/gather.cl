// The reader needs random access but observes only the second column.
fn main():i32 {
    var rows:Array<(u64,u64)> = [];
    var i:usize = 0;
    while i < 1048576 {
        let n = i as u64;
        rows.push((n * 11, n * n + 17));
        i += 1;
    }
    var digest:u64 = 0;
    var index:usize = 857;
    i = 0;
    while i < 8000000 {
        index = (index * 1664525 + 1013904223) % rows.len();
        digest += rows.at(index).1;
        i += 1;
    }
    println(digest);
    return 0;
}
