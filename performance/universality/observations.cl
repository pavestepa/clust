// Exercise typed reads without exposing internal array or record layouts to C.
struct Amount {
    pub code: u16;
    pub units: u32;
    new(n: u32) { self.code = 7; self.units = n; }
}

struct Row {
    pub key: u64;
    pub amount: Amount;
    new(key: u64, n: u32) { self.key = key; self.amount = Amount.new(n); }
}

struct Bucket {
    pub rows: Array<Row>;
    pub other: Array<Row>;
    new() {
        let a: Array<Row> = [];
        let b: Array<Row> = [];
        self.rows = a;
        self.other = b;
    }
}

struct Store {
    pub active: Bucket;
    new() { self.active = Bucket.new(); }
}

fn words(input: Array<u16>): u64 {
    let count = input.len();
    var i: usize = 0;
    var total: u64 = 0;
    while count > i {
        total += input.at(i) as u64;
        i += 1;
    }
    return total;
}

fn amounts(input: Array<Row>): u64 {
    var total: u64 = 0;
    var i: usize = 0;
    while i < input.len() {
        let value = input.at(i).amount.units as u64;
        total = value + total;
        i = 1 + i;
    }
    return total;
}

fn keys(store: Store): u64 {
    var i: usize = 0;
    var total: u64 = 0;
    while i < store.active.rows.len() {
        total += store.active.rows.at(i).key;
        i += 1;
    }
    return total;
}

fn positives(input: Array<i32>): u64 {
    var i: usize = 0;
    var total: u64 = 0;
    while i < input.len() {
        if input.at(i) > 0 { total += 1; }
        i += 1;
    }
    return total;
}

fn pairs(input: Array<u16>): u64 {
    var total: u64 = 0;
    var i: usize = 0;
    while i + 2 <= input.len() {
        if input.at(i) > 2000 {
            total += input.at(i + 1) as u64;
        } else {
            total += 1;
        }
        total += input.at(i) as u64;
        i += 2;
    }
    return total;
}

fn windows(input: Array<u16>): u64 {
    var i: usize = 0;
    var total: u64 = 0;
    while i < input.len() {
        if i + 3 > input.len() { break; }
        var j: usize = 0;
        while j < 3 {
            total += input.at(i + 2) as u64;
            j += 1;
        }
        i += 3;
    }
    return total;
}

pub extern "C" fn observe(data: Array<u8>): u64 {
    var store = Store.new();
    var values: Array<u16> = [];
    var signs: Array<i32> = [];
    var i: usize = 0;
    while i < data.len() {
        let x = data.at(i) as u32;
        values.push((x * 257) as u16);
        signs.push((x as i32) - 128);
        store.active.rows.push(Row.new((i as u64) + 1, x * 16843009));
        i += 1;
    }
    return words(values) + 3 * amounts(store.active.rows) + keys(store) +
           5 * positives(signs) + 7 * pairs(values) + 11 * windows(values);
}
