// Eager left-to-right transformations. Predicates see each visited
// element once. No temporary array is needed for a reduction.
pub fn map<T: Copy, U>(items: Array<T>, transform: (T) => U): Array<U> {
    var result: Array<U> = [];
    result.reserve(items.len());
    var i: usize = 0;
    while i < items.len() {
        let item = items.at(i);
        result.push(transform(item));
        i += 1;
    }
    return result;
}

pub fn filter<T: Copy>(items: Array<T>, keep: (T) => bool): Array<T> {
    var result: Array<T> = [];
    var i: usize = 0;
    while i < items.len() {
        let item = items.at(i);
        if keep(item) { result.push(item); }
        i += 1;
    }
    return result;
}

pub fn any<T: Copy>(items: Array<T>, test: (T) => bool): bool {
    var i: usize = 0;
    while i < items.len() {
        let item = items.at(i);
        if test(item) { return true; }
        i += 1;
    }
    return false;
}

pub fn all<T: Copy>(items: Array<T>, test: (T) => bool): bool {
    var i: usize = 0;
    while i < items.len() {
        let item = items.at(i);
        if !test(item) { return false; }
        i += 1;
    }
    return true;
}

pub fn fold<T: Copy, U: Copy>(items: Array<T>, initial: U, step: (U, T) => U): U {
    var result = initial;
    var i: usize = 0;
    while i < items.len() {
        let item = items.at(i);
        result = step(result, item);
        i += 1;
    }
    return result;
}
