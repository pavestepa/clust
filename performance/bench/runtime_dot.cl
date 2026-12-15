extern "C" fn getchar(): i32;

fn sum(data: Array<u64>, other: Array<u64>): u64 {
    var total: u64 = 0;
    var i: usize = 0;
    while i < data.len() {
        total += data[i] * other[i];
        i += 1;
    }
    return total;
}

fn input(): i32 {
    unsafe* {
        let byte = getchar();
        if byte < 0 { return 0; }
        return byte;
    }
}

fn main(): i32 {
    let n = 65536 + (input() as usize);
    var seed = input() as u64;
    var data: Array<u64> = [];
    var other: Array<u64> = [];
    var i: usize = 0;
    while i < n {
        seed = seed * 6364136223846793005 + 1;
        data.push(seed);
        i += 1;
    }
    i = 0;
    let m = 65536 + (input() as usize);
    while i < m {
        seed = seed * 6364136223846793005 + 1;
        other.push(seed);
        i += 1;
    }
    var r: usize = 0;
    var checksum: u64 = 0;
    while r < 4096 {
        data[r] = checksum;
        checksum += sum(data, other);
        r += 1;
    }
    println(checksum);
    return 0;
}
