// The same loader serves both observed snapshots and dead field snapshots.
// Renaming these declarations must not affect the optimization.
class Record {
    pub key: usize
    pub payload: Array<u8>
    pub visible: bool

    new(key: usize) {
        self.key = key;
        let empty: Array<u8> = [];
        self.payload = empty;
        self.visible = false;
    }

    pub fn replace(var self, bytes: Array<u8>) { self.payload = bytes.copy(); }
    pub fn set_visible(var self, value: bool) { self.visible = value; }
}

class Repository {
    pub rows: Array<Record>
    new(bytes: Array<u8>) {
        var rows: Array<Record> = [];
        var row = Record.new(0);
        row.replace(bytes);
        row.set_visible(true);
        rows.push(row);
        self.rows = rows;
    }

    pub fn load(self, var item: Record) {
        let saved = self.rows[item.key];
        item.replace(saved.payload);
        item.set_visible(saved.visible);
    }

    pub fn load_observed(self, var item: Record) {
        let saved = self.rows[item.key];
        item.replace(saved.payload);
        assert(item.payload.len() == 3);
        item.set_visible(saved.visible);
    }
}

fn overwrite(repository: Repository, bytes: Array<u8>, var item: Record) {
    repository.load(item);
    item.replace(bytes);
}

fn observe(repository: Repository, bytes: Array<u8>, var item: Record) {
    repository.load(item);
    assert(item.payload.len() == 3 && item.payload[0] == 7);
    item.replace(bytes);
}

fn branch(repository: Repository, bytes: Array<u8>, var item: Record, choose: bool) {
    repository.load(item);
    if choose { item.replace(bytes); }
}

fn retain(repository: Repository, bytes: Array<u8>, var item: Record): Array<u8> {
    repository.load(item);
    let old = item.payload.copy();
    item.replace(bytes);
    return old;
}

fn observed_loader(repository: Repository, bytes: Array<u8>, var item: Record) {
    repository.load_observed(item);
    item.replace(bytes);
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

fn overwrite_pair(source: Pair, bytes: Array<u8>, var item: Pair) {
    load_pair(source, item);
    item.set_right(bytes);
}

class Resource {
    pub payload: Array<u8>
    new() { let empty: Array<u8> = []; self.payload = empty; }
    pub fn replace(var self, bytes: Array<u8>) { self.payload = bytes.copy(); }
    drop() { assert(self.payload.len() == 2); }
}

fn load_resource(bytes: Array<u8>, var item: Resource) { item.replace(bytes); }
fn resource(bytes: Array<u8>, other: Array<u8>, var item: Resource) {
    load_resource(bytes, item);
    item.replace(other);
}

fn main(): i32 {
    let original: Array<u8> = [7, 8, 9];
    let replacement: Array<u8> = [4, 5];
    let repository = Repository.new(original);
    var item = Record.new(0);
    overwrite(repository, replacement, item);
    assert(item.visible && item.payload.len() == 2 && item.payload[0] == 4);
    item.payload[0] = 99;
    assert(replacement[0] == 4 && repository.rows[0].payload[0] == 7);
    observe(repository, replacement, item);
    branch(repository, replacement, item, false);
    assert(item.payload.len() == 3 && item.payload[0] == 7);
    branch(repository, replacement, item, true);
    assert(item.payload.len() == 2 && item.payload[0] == 4);
    let old = retain(repository, replacement, item);
    assert(old.len() == 3 && old[0] == 7 && item.payload[0] == 4);
    observed_loader(repository, replacement, item);
    assert(item.visible && item.payload[0] == 4);
    var large: Array<u8> = [];
    while large.len() < 300 { large.push(6); }
    overwrite(repository, large, item);
    assert(item.visible && item.payload.len() == 300 && item.payload.capacity() == 300);
    assert(item.payload[299] == 6 && repository.rows[0].payload.len() == 3);
    overwrite(repository, replacement, item);
    assert(item.payload.len() == 2 && item.payload.capacity() == 2);
    let empty: Array<u8> = [];
    overwrite(repository, empty, item);
    assert(item.visible && item.payload.len() == 0 && item.payload.capacity() == 0);
    var pair = Pair.new();
    pair.set_left(original);
    pair.set_right(original);
    pair.set_flag(true);
    var target = Pair.new();
    overwrite_pair(pair, replacement, target);
    assert(target.flag && target.left.len() == 3 && target.right.len() == 2);
    target.left[0] = 100;
    target.right[0] = 101;
    assert(pair.left[0] == 7 && pair.right[0] == 7 && replacement[0] == 4);
    var owned = Resource.new();
    resource(original, replacement, owned);
    return 0;
}
