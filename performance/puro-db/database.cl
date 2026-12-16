// Sorted primary keys and a chained secondary index. Zero ends a chain.
// Stable row IDs survive updates and logical deletion.
extern "C" fn getchar(): i32;

class Account {
    pub key: usize;
    pub region: usize;
    pub enabled: usize;
    pub registered: usize;
    pub version: usize;
    pub discount: usize;
    new(i: usize, seed: usize) {
        key = 3 * i + 17;
        region = (73 * i + seed) % 256;
        enabled = (i + seed) % 13;
        registered = i / 31;
        version = 1;
        discount = (i + 7) % 8;
    }
}

class Invoice {
    pub id: usize;
    pub account: usize;
    pub link: usize;
    pub amount: u64;
    pub status: usize;
    pub created: usize;
    pub currency: usize;
    pub revision: usize;
    new(i: usize, fk: usize, next: usize, value: u64, state: usize) {
        id = i;
        account = fk;
        link = next;
        amount = value;
        status = state;
        created = i / 17;
        currency = fk % 4;
        revision = state + 1;
    }
}

fn lookup(accounts: Array<Account>, key: usize): usize {
    var lo: usize = 0;
    var hi = accounts.len();
    while lo < hi {
        let mid = lo + (hi - lo) / 2;
        let found = accounts.at(mid).key;
        if found == key { return mid; }
        if found < key { lo = mid + 1; } else { hi = mid; }
    }
    return accounts.len();
}

fn revise(var invoices: Array<Invoice>, id: usize, status: usize) {
    let fk = invoices.at(id).account;
    let previous = invoices.at(id).link;
    let price = invoices.at(id).amount;
    invoices.set(id, Invoice.new(id, fk, previous, price + 37, status));
}

fn subtotal(invoices: Array<Invoice>, first: usize, key: usize, limit: u64): u64 {
    var cursor = first;
    var total: u64 = 0;
    while cursor != 0 {
        let pos = cursor - 1;
        let row = invoices.at(pos);
        let price = row.amount;
        let state = row.status;
        let owner = row.account;
        cursor = row.link;
        if owner == key && state != 0 && price >= limit { total += price; }
    }
    return total;
}

fn query(accounts: Array<Account>, invoices: Array<Invoice>, heads: Array<usize>,
         var groups: Array<u64>, limit: u64) {
    var i: usize = 0;
    while i < accounts.len() {
        let key = accounts.at(i).key;
        if accounts.at(i).enabled != 0 {
            let zone = accounts.at(i).region;
            let value = subtotal(invoices, heads.at(i), key, limit);
            let updated = groups.at(zone) + value;
            groups.set(zone, updated);
        }
        i += 1;
    }
}

// Order by (sum, region) with the region in the low eight bits.
fn sift(var rows: Array<u64>, start: usize, end: usize) {
    var root = start;
    while root * 2 + 1 < end {
        var child = root * 2 + 1;
        if child + 1 < end && rows.at(child) < rows.at(child + 1) { child += 1; }
        let top = rows.at(root);
        let other = rows.at(child);
        if top >= other { return; }
        rows.set(root, other);
        rows.set(child, top);
        root = child;
    }
}

fn rank(var rows: Array<u64>) {
    var i: usize = 0;
    while i < rows.len() {
        let value = rows.at(i) * 256 + (i as u64);
        rows.set(i, value);
        i += 1;
    }
    let count = rows.len();
    var n = count / 2;
    while n > 0 { n -= 1; sift(rows, n, count); }
    n = rows.len();
    while n > 1 {
        n -= 1;
        let first = rows.at(0);
        let last = rows.at(n);
        rows.set(0, last);
        rows.set(n, first);
        sift(rows, 0, n);
    }
}

fn main(): i32 {
    var seed: usize = 0;
    unsafe* { seed = (getchar() as u8) as usize; }
    var accounts: Array<Account> = [];
    var heads: Array<usize> = [];
    var invoices: Array<Invoice> = [];
    var sums: Array<u64> = [];
    var i: usize = 0;
    while i < 32768 {
        accounts.push(Account.new(i, seed));
        heads.push(0);
        i += 1;
    }
    i = 0;
    var x = seed;
    while i < 300001 {
        x = (x * 1664525 + 1013904223) % 4294967296;
        let owner = (x / 1024) % 32768;
        let fk = owner * 3 + 17;
        let next = heads.at(owner);
        let price = ((x % 10000) + 1) as u64;
        invoices.push(Invoice.new(i, fk, next, price, (i % 5) + 1));
        heads.set(owner, i + 1);
        i += 1;
    }
    i = 0;
    while i < invoices.len() {
        revise(invoices, i, (i / 97) % 3);
        i += 97;
    }
    i = 0;
    while i < 256 { sums.push(0); i += 1; }
    let threshold = (seed * 9 + 1000) as u64;
    query(accounts, invoices, heads, sums, threshold);
    rank(sums);
    var digest: u64 = 0;
    i = 0;
    while i < sums.len() {
        digest += sums.at(i) * ((i + 1) as u64);
        i += 1;
    }
    println(digest);
    println(sums.at(255));
    var trace: u64 = 0;
    i = 0;
    while i < 4096 {
        let key = ((seed + i * 139) % 32768) * 3 + 17;
        let row = lookup(accounts, key);
        trace += subtotal(invoices, heads.at(row), key, threshold);
        i += 1;
    }
    println(trace);
    println(lookup(accounts, 1));
    return 0;
}
