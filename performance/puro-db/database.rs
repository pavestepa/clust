// The dense version retains only queried fields. --cfg full keeps every column.
#![allow(dead_code)]
use std::io::{self, Read};

const N: usize = 32768;
const M: usize = 300001;
struct Account {
    key: usize,
    region: usize,
    enabled: usize,
    #[cfg(full)]
    rest: [usize; 3],
}

struct Invoice {
    account: usize,
    link: usize,
    amount: u64,
    status: usize,
    #[cfg(full)]
    rest: [usize; 4],
}

impl Invoice {
    fn new(_id: usize, account: usize, link: usize, amount: u64, status: usize) -> Self {
        Self {
            account,
            link,
            amount,
            status,
            #[cfg(full)]
            rest: [_id, _id / 17, account % 4, status + 1],
        }
    }
}

fn lookup(a: &[Account], key: usize) -> usize {
    let (mut lo, mut hi) = (0, a.len());
    while lo < hi {
        let mid = lo + (hi - lo) / 2;
        let found = a[mid].key;
        if found == key {
            return mid;
        }
        if found < key {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    a.len()
}

fn subtotal(rows: &[Invoice], mut cursor: usize, key: usize, limit: u64) -> u64 {
    let mut total = 0;
    while cursor != 0 {
        let row = &rows[cursor - 1];
        cursor = row.link;
        if row.account == key && row.status != 0 && row.amount >= limit {
            total += row.amount;
        }
    }
    total
}

fn sift(rows: &mut [u64], mut root: usize, end: usize) {
    while root * 2 + 1 < end {
        let mut child = root * 2 + 1;
        if child + 1 < end && rows[child] < rows[child + 1] {
            child += 1;
        }
        if rows[root] >= rows[child] {
            return;
        }
        rows.swap(root, child);
        root = child;
    }
}

fn rank(rows: &mut [u64]) {
    for (i, s) in rows.iter_mut().enumerate() {
        *s = *s * 256 + i as u64;
    }
    for n in (0..rows.len() / 2).rev() {
        sift(rows, n, rows.len());
    }
    for n in (1..rows.len()).rev() {
        rows.swap(0, n);
        sift(rows, 0, n);
    }
}

fn main() {
    let mut byte = [0];
    io::stdin().read_exact(&mut byte).unwrap();
    let seed = usize::from(byte[0]);
    let mut accounts = Vec::with_capacity(N);
    let mut heads = vec![0usize; N];
    let mut invoices = Vec::with_capacity(M);
    for i in 0..N {
        accounts.push(Account {
            key: 3 * i + 17,
            region: (73 * i + seed) % 256,
            enabled: (i + seed) % 13,
            #[cfg(full)]
            rest: [i / 31, 1, (i + 7) % 8],
        });
    }
    let mut x = seed;
    for i in 0..M {
        x = (x * 1664525 + 1013904223) % 4294967296;
        let owner = (x / 1024) % N;
        invoices.push(Invoice::new(
            i,
            owner * 3 + 17,
            heads[owner],
            (x % 10000 + 1) as u64,
            i % 5 + 1,
        ));
        heads[owner] = i + 1;
    }
    for i in (0..M).step_by(97) {
        let old = &invoices[i];
        invoices[i] = Invoice::new(i, old.account, old.link, old.amount + 37, (i / 97) % 3);
    }
    let threshold = (1000 + seed * 9) as u64;
    let mut sums = [0u64; 256];
    for (account, &head) in accounts.iter().zip(&heads) {
        if account.enabled != 0 {
            sums[account.region] += subtotal(&invoices, head, account.key, threshold);
        }
    }
    rank(&mut sums);
    let digest: u64 = sums
        .iter()
        .enumerate()
        .map(|(i, &s)| s * (i as u64 + 1))
        .sum();
    println!("{digest}");
    println!("{}", sums[255]);
    let mut trace = 0u64;
    for i in 0..4096 {
        let key = ((seed + i * 139) % N) * 3 + 17;
        let row = lookup(&accounts, key);
        trace += subtotal(&invoices, heads[row], key, threshold);
    }
    println!("{trace}");
    println!("{}", lookup(&accounts, 1));
}
