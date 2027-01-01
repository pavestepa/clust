// The same loader serves both observed snapshots and dead field snapshots.
// Renaming these declarations must not affect the optimization.
class Envelope {
    pub key: usize
    pub contents: Array<u8>
    pub enabled: bool

    new(key: usize) {
        self.key = key;
        let empty: Array<u8> = [];
        self.contents = empty;
        self.enabled = false;
    }

    pub fn assign(var self, bytes: Array<u8>) { self.contents = bytes.copy(); }
    pub fn set_enabled(var self, value: bool) { self.enabled = value; }
}

class Depot {
    pub rows: Array<Envelope>
    new(bytes: Array<u8>) {
        var rows: Array<Envelope> = [];
        var row = Envelope.new(0);
        row.assign(bytes);
        row.set_enabled(true);
        rows.push(row);
        self.rows = rows;
    }

    pub fn load(self, var item: Envelope) {
        let saved = self.rows[item.key];
        item.assign(saved.contents);
        item.set_enabled(saved.enabled);
    }

    pub fn load_observed(self, var item: Envelope) {
        let saved = self.rows[item.key];
        item.assign(saved.contents);
        assert(item.contents.len() == 3);
        item.set_enabled(saved.enabled);
    }
}

fn refresh(repository: Depot, bytes: Array<u8>, var item: Envelope) {
    repository.load(item);
    item.assign(bytes);
}

fn observe(repository: Depot, bytes: Array<u8>, var item: Envelope) {
    repository.load(item);
    assert(item.contents.len() == 3 && item.contents[0] == 7);
    item.assign(bytes);
}

fn branch(repository: Depot, bytes: Array<u8>, var item: Envelope, choose: bool) {
    repository.load(item);
    if choose { item.assign(bytes); }
}

fn retain(repository: Depot, bytes: Array<u8>, var item: Envelope): Array<u8> {
    repository.load(item);
    let old = item.contents.copy();
    item.assign(bytes);
    return old;
}

fn observed_loader(repository: Depot, bytes: Array<u8>, var item: Envelope) {
    repository.load_observed(item);
    item.assign(bytes);
}

class Pair {
    pub left: Array<u8>
    pub flag: bool
    pub right: Array<u8>
    new() {
        let left: Array<u8> = [];
        let right: Array<u8> = [];
        self.left = left;
        self.flag = false;
        self.right = right;
    }
    pub fn set_left(var self, bytes: Array<u8>) { self.left = bytes.copy(); }
    pub fn set_flag(var self, flag: bool) { self.flag = flag; }
    pub fn set_right(var self, bytes: Array<u8>) { self.right = bytes.copy(); }
}

fn load_pair(source: Pair, var item: Pair) {
    item.set_left(source.left);
    item.set_right(source.right);
    item.set_flag(source.flag);
}

fn refresh_pair(source: Pair, bytes: Array<u8>, var item: Pair) {
    load_pair(source, item);
    item.set_right(bytes);
}

class Resource {
    pub contents: Array<u8>
    new() { let empty: Array<u8> = []; self.contents = empty; }
    pub fn assign(var self, bytes: Array<u8>) { self.contents = bytes.copy(); }
    drop() { assert(self.contents.len() == 2); }
}

fn load_resource(bytes: Array<u8>, var item: Resource) { item.assign(bytes); }
fn resource(bytes: Array<u8>, other: Array<u8>, var item: Resource) {
    load_resource(bytes, item);
    item.assign(other);
}

fn main(): i32 {
    let original: Array<u8> = [7, 8, 9];
    let assignment: Array<u8> = [4, 5];
    let repository = Depot.new(original);
    var item = Envelope.new(0);
    refresh(repository, assignment, item);
    assert(item.enabled && item.contents.len() == 2 && item.contents[0] == 4);
    item.contents[0] = 99;
    assert(assignment[0] == 4 && repository.rows[0].contents[0] == 7);
    observe(repository, assignment, item);
    branch(repository, assignment, item, false);
    assert(item.contents.len() == 3 && item.contents[0] == 7);
    branch(repository, assignment, item, true);
    assert(item.contents.len() == 2 && item.contents[0] == 4);
    let old = retain(repository, assignment, item);
    assert(old.len() == 3 && old[0] == 7 && item.contents[0] == 4);
    observed_loader(repository, assignment, item);
    assert(item.enabled && item.contents[0] == 4);
    var large: Array<u8> = [];
    while large.len() < 300 { large.push(6); }
    refresh(repository, large, item);
    assert(item.enabled && item.contents.len() == 300 && item.contents.capacity() == 300);
    assert(item.contents[299] == 6 && repository.rows[0].contents.len() == 3);
    refresh(repository, assignment, item);
    assert(item.contents.len() == 2 && item.contents.capacity() == 2);
    let empty: Array<u8> = [];
    refresh(repository, empty, item);
    assert(item.enabled && item.contents.len() == 0 && item.contents.capacity() == 0);
    var pair = Pair.new();
    pair.set_left(original);
    pair.set_right(original);
    pair.set_flag(true);
    var target = Pair.new();
    refresh_pair(pair, assignment, target);
    assert(target.flag && target.left.len() == 3 && target.right.len() == 2);
    target.left[0] = 100;
    target.right[0] = 101;
    assert(pair.left[0] == 7 && pair.right[0] == 7 && assignment[0] == 4);
    var owned = Resource.new();
    resource(original, assignment, owned);
    return 0;
}
