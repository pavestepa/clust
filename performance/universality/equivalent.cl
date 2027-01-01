// Alternate sources for the same public ABI and results. The harness keeps
// the original KV, graph, frame parser and literal predicate unchanged.
fn measure(input: Array<u8>): u64 {
    let count = input.len();
    var cursor: usize = 0;
    var result: u64 = 0;
    while count > cursor {
        let amount = input.at(cursor) as u64;
        result = amount + result;
        cursor = 1 + cursor;
    }
    return result;
}

fn deliver(data: Array<u8>, start: usize, n: usize): u64 {
    var body: Array<u8> = [];
    append_range(body, data, start, n);
    return measure(body);
}

fn classify(line: Array<u8>): bool {
    return contains_error(line);
}

fn is_match(line: Array<u8>): bool {
    return classify(line);
}

pub extern "C" fn world(data: Array<u8>): u64 {
    let n = data.len() / 2;
    var x: Array<u8> = [];
    append_range(x, data, 0, n);
    var tick: usize = 0;
    while tick < 32 {
        var i: usize = 0;
        while n > i {
            let velocity = data.at(i + n) as u32;
            let position = x.at(i) as u32;
            let value = ((velocity + position) & 255) as u8;
            x.set(i, value);
            i = i + 1;
        }
        tick += 1;
    }
    var j: usize = 0;
    var total: u64 = 0;
    while n > j {
        let weight = (1 + j) as u64;
        let item = x.at(j) as u64;
        total = item * weight + total;
        j = 1 + j;
    }
    return total;
}
