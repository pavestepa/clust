// Same five exports, input layouts and result oracles as kernels.cl.
// These versions keep the data behind owning classes and methods.
use core.bytes.{append_range, append_zeros, match_text};

class Table {
    cells: Array<u8>
    mask: u16

    new(mask: u16) {
        var cells: Array<u8> = [];
        cells.reserve((mask as usize) + 1);
        append_zeros(cells, (mask as usize) + 1);
        self.cells = cells;
        self.mask = mask;
    }

    fn lookup(self, key: usize): u8 { return self.cells.at(key); }

    pub fn apply(var self, data: Array<u8>): u64 {
        var total: u64 = 0;
        var i: usize = 0;
        while i + 4 <= data.len() {
            let code = (data.at(i) as u16) + (data.at(i + 1) as u16) * 256;
            let key = (code & self.mask) as usize;
            let op = (data.at(i + 2) as u32) & 3;
            total += (self.lookup(key) as u64) * ((i + 1) as u64);
            if op == 0 { self.cells.set(key, data.at(i + 3) + 0); }
            else if op == 1 { self.cells.set(key, 0); }
            i += 4;
        }
        return total;
    }
}

fn kv_batch(data: Array<u8>): u64 {
    var table = Table.new(4095);
    return table.apply(data);
}

class Message {
    body: Array<u8>
    topic: u8

    new(topic: u8) {
        let empty: Array<u8> = [];
        self.body = empty;
        self.topic = topic;
    }

    pub fn selected(self): bool { return (self.topic & 3) == 1; }

    pub fn receive(var self, data: Array<u8>, start: usize, n: usize) {
        append_range(self.body, data, start, n);
    }

    pub fn sum(self): u64 {
        var total: u64 = 0;
        var j: usize = 0;
        while j < self.body.len() {
            total += self.body.at(j) as u64;
            j += 1;
        }
        return total;
    }
}

fn mq_batch(data: Array<u8>): u64 {
    var i: usize = 0;
    var total: u64 = 0;
    while i + 2 <= data.len() {
        let n = data.at(i + 1) as usize;
        if i + 2 + n > data.len() { break; }
        var message = Message.new(data.at(i) + 0);
        if message.selected() {
            message.receive(data, i + 2, n);
            total += ((i + 1) as u64) * ((n + 1) as u64) + message.sum();
        }
        i += n + 2;
    }
    return total;
}

fn locate(data: Array<u8>, start: usize, byte: u8): usize {
    var i = start;
    while i < data.len() {
        if data.at(i) == byte { return i; }
        i += 1;
    }
    return data.len();
}

class LogRecord {
    bytes: Array<u8>
    new() {
        let empty: Array<u8> = [];
        self.bytes = empty;
    }

    pub fn read(var self, data: Array<u8>, start: usize, n: usize) {
        append_range(self.bytes, data, start, n);
    }

    pub fn contains_error(self): bool {
        var i = locate(self.bytes, 0, 69);
        while i < self.bytes.len() {
            if match_text(self.bytes, i, "ERROR") { return true; }
            i = locate(self.bytes, i + 1, 69);
        }
        return false;
    }
}

fn logs_batch(data: Array<u8>): u64 {
    var start: usize = 0;
    var count: u64 = 0;
    while start < data.len() {
        let end = locate(data, start, 10);
        var row = LogRecord.new();
        row.read(data, start, end - start);
        if row.contains_error() { count += 1; }
        start = end + 1;
    }
    return count;
}

class World {
    position: Array<u8>
    velocity: Array<u8>
    new() {
        let x: Array<u8> = [];
        let v: Array<u8> = [];
        self.position = x;
        self.velocity = v;
    }

    pub fn load(var self, data: Array<u8>) {
        let n = data.len() / 2;
        append_range(self.position, data, 0, n);
        append_range(self.velocity, data, n, n);
    }

    pub fn step(var self) {
        var i: usize = 0;
        while i < self.position.len() {
            let next = (self.position.at(i) as u32) + (self.velocity.at(i) as u32);
            self.position.set(i, (next & 255) as u8);
            i += 1;
        }
    }

    pub fn checksum(self): u64 {
        var j: usize = 0;
        var total: u64 = 0;
        while j < self.position.len() {
            total += ((j + 1) as u64) * (self.position.at(j) as u64);
            j += 1;
        }
        return total;
    }
}

fn world_batch(data: Array<u8>): u64 {
    var state = World.new();
    state.load(data);
    var tick: usize = 0;
    while tick < 32 {
        state.step();
        tick += 1;
    }
    return state.checksum();
}

fn word(data: Array<u8>, index: usize): usize {
    let p = index * 4;
    return (data.at(p) as usize) + (data.at(p + 1) as usize) * 256 +
        (data.at(p + 2) as usize) * 65536 + (data.at(p + 3) as usize) * 16777216;
}

class Search {
    seen: Array<u8>
    work: Array<usize>

    new(n: usize) {
        var seen: Array<u8> = [];
        seen.reserve(n);
        append_zeros(seen, n);
        var work: Array<usize> = [];
        work.reserve(n);
        self.seen = seen;
        self.work = work;
    }

    pub fn visit(var self, target: usize) {
        if self.seen.at(target) == 0 {
            self.seen.set(target, 1);
            self.work.push(target);
        }
    }
    pub fn count(self): usize { return self.work.len(); }
    pub fn node(self, i: usize): usize { return self.work.at(i); }
}

fn graph_batch(data: Array<u8>): u64 {
    let n = word(data, 0);
    var search = Search.new(n);
    search.visit(word(data, 1));
    var i: usize = 0;
    var total: u64 = 0;
    while i < search.count() {
        let node = search.node(i);
        total += ((i + 1) as u64) * ((node + 1) as u64);
        var j = word(data, node + 2);
        let end = word(data, node + 3);
        while j < end {
            search.visit(word(data, n + 3 + j));
            j += 1;
        }
        i += 1;
    }
    return total;
}

pub extern "C" fn kv(data: Array<u8>): u64 { return kv_batch(data); }

pub extern "C" fn logs(data: Array<u8>): u64 { return logs_batch(data); }

pub extern "C" fn mq(data: Array<u8>): u64 { return mq_batch(data); }

pub extern "C" fn world(data: Array<u8>): u64 { return world_batch(data); }

pub extern "C" fn graph(data: Array<u8>): u64 { return graph_batch(data); }
