use core.cmp.compare_i32;
use core.option.Option;

// Bottom-up stable merge sort. Equal elements come from the left run
// first. Reuse a single scratch allocation across all passes.
pub fn sort_by<T: Copy>(var items: Array<T>, compare: (T, T) => i32) {
    let n = items.len();
    if n < 2 { return; }
    var scratch: Array<T> = [];
    scratch.reserve(n);
    var width: usize = 1;
    while width < n {
        scratch.clear();
        var start: usize = 0;
        while start < n {
            let mid = if width < n - start { start + width } else { n };
            let end = if width < n - mid { mid + width } else { n };
            var i = start;
            var j = mid;
            while i < mid && j < end {
                let left = items.at(i);
                let right = items.at(j);
                if compare(left, right) <= 0 {
                    scratch.push(left);
                    i += 1;
                } else {
                    scratch.push(right);
                    j += 1;
                }
            }
            while i < mid { scratch.push(items.at(i)); i += 1; }
            while j < end { scratch.push(items.at(j)); j += 1; }
            start = end;
        }
        var k: usize = 0;
        while k < n {
            items.set(k, scratch.at(k));
            k += 1;
        }
        if width > n / 2 { break; }
        width = width * 2;
    }
}

pub fn sort(var items: Array<i32>) { sort_by<i32>(items, compare_i32); }

// Search the first equal element in an array sorted by the same comparator.
pub fn binary_search_by<T: Copy>(items: Array<T>, key: T, compare: (T, T) => i32): Option<usize> {
    var low: usize = 0;
    var high = items.len();
    while low < high {
        let mid = low + (high - low) / 2;
        let item = items.at(mid);
        if compare(item, key) < 0 { low = mid + 1; }
        else { high = mid; }
    }
    if low < items.len() {
        let item = items.at(low);
        if compare(item, key) == 0 { return Option.Some(low); }
    }
    return Option.None;
}

pub fn binary_search(items: Array<i32>, key: i32): Option<usize> {
    return binary_search_by<i32>(items, key, compare_i32);
}
