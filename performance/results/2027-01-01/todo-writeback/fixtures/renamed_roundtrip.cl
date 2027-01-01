// The slot and byte fields occupy different positions from the Todo model.
class Record {
    pub active: bool
    pub slot: usize
    pub payload: Array<u8>
    pub extra: Array<u8>
    new(slot: usize, bytes: Array<u8>) {
        self.active = false;
        self.slot = slot;
        self.payload = bytes.copy();
        let other: Array<u8> = [44];
        self.extra = other;
    }
    pub fn replace(var self, bytes: Array<u8>) { self.payload = bytes.copy(); }
    pub fn set_active(var self, value: bool) { self.active = value; }
    pub fn move_slot(var self, value: usize) { self.slot = value; }
}

class Ledger {
    pub backup: Array<Record>
    pub values: Array<Record>
    new(value: u8) {
        let start: Array<u8> = [value, 2, 3];
        let second: Array<u8> = [90, 8, 7];
        let empty: Array<u8> = [];
        var backup: Array<Record> = [];
        backup.push(Record.new(0, second));
        self.backup = backup;
        var values: Array<Record> = [];
        values.push(Record.new(0, start));
        values.push(Record.new(1, second));
        values.push(Record.new(2, empty));
        self.values = values;
    }
    pub fn read_row(self, var item: Record) {
        let commitd = self.values[item.slot];
        item.replace(commitd.payload);
        item.set_active(commitd.active);
    }
    pub fn commit(var self, item: Record) {
        var commitd = self.values[item.slot];
        commitd.replace(item.payload);
        commitd.set_active(item.active);
    }
    pub fn commit_previous(var self, item: Record) {
        var commitd = self.values[item.slot - 1];
        commitd.replace(item.payload);
    }
    pub fn commit_backup(var self, item: Record) {
        var commitd = self.backup[item.slot];
        commitd.replace(item.payload);
    }
    pub fn commit_other_field(var self, item: Record) {
        var commitd = self.values[item.slot];
        commitd.replace(item.extra);
    }
    pub fn commit_with_effect(var self, item: Record) {
        var commitd = self.values[item.slot];
        commitd.payload[0] = 100;
        commitd.replace(item.payload);
    }
}

// Both proven calls should reuse one private variant.
fn mark(var table: Ledger, var item: Record, value: bool) {
    table.read_row(item);
    item.set_active(value);
    table.commit(item);
}
fn refresh(var table: Ledger, var item: Record) {
    table.read_row(item);
    table.commit(item);
}

fn edit(var table: Ledger, var item: Record) {
    table.read_row(item);
    item.payload[0] = 55;
    table.commit(item);
}
fn redirect(var table: Ledger, var item: Record) {
    table.read_row(item);
    item.move_slot(1);
    table.commit(item);
}
fn other_row(var table: Ledger, var item: Record) {
    table.read_row(item);
    table.commit_previous(item);
}
fn other_store(var table: Ledger, var second: Ledger, var item: Record) {
    table.read_row(item);
    second.commit(item);
}
fn other_array(var table: Ledger, var item: Record) {
    table.read_row(item);
    table.commit_backup(item);
}
fn other_field(var table: Ledger, var item: Record) {
    table.read_row(item);
    table.commit_other_field(item);
}
fn other_item(var table: Ledger, var item: Record, second: Record) {
    table.read_row(item);
    table.commit(second);
}
fn side_effect(var table: Ledger, var item: Record) {
    table.read_row(item);
    table.commit_with_effect(item);
}
fn corrupt(var table: Ledger) { table.values[0].payload[0] = 77; }
fn intervening(var table: Ledger, var item: Record) {
    table.read_row(item);
    corrupt(table);
    table.commit(item);
}
fn join(var table: Ledger, var item: Record, read: bool) {
    if read { table.read_row(item); }
    table.commit(item);
}

fn main(): i32 {
    let empty: Array<u8> = [];
    var table = Ledger.new(10);
    var item = Record.new(0, empty);
    mark(table, item, true);
    assert(item.active && table.values[0].active && item.payload[0] == 10);
    item.payload[0] = 99;
    assert(table.values[0].payload[0] == 10);
    table.values[0].payload.reserve(32);
    assert(table.values[0].payload.capacity() >= 32);
    mark(table, item, false);
    assert(!item.active && !table.values[0].active && item.payload[0] == 10);
    assert(table.values[0].payload.capacity() == 3 && item.payload.capacity() == 3);
    item.move_slot(2);
    table.values[2].payload.reserve(16);
    refresh(table, item);
    assert(table.values[2].payload.capacity() == 0 && item.payload.len() == 0);
    var long: Array<u8> = [];
    while long.len() < 300 { long.push(4); }
    table.values[2].replace(long);
    refresh(table, item);
    item.payload[299] = 5;
    assert(table.values[2].payload[299] == 4 && item.payload.capacity() == 300);
    item.move_slot(0);
    edit(table, item);
    assert(table.values[0].payload[0] == 55);
    redirect(table, item);
    assert(table.values[1].payload[0] == 55);
    table.values[1].payload[0] = 56;
    other_row(table, item);
    assert(table.values[0].payload[0] == 56);
    item.move_slot(0);
    var second = Ledger.new(33);
    other_store(table, second, item);
    assert(second.values[0].payload[0] == 56);
    other_array(table, item);
    assert(table.backup[0].payload[0] == 56);
    other_field(table, item);
    assert(table.values[0].payload[0] == 44);
    let alternative = Record.new(0, long);
    other_item(table, item, alternative);
    assert(table.values[0].payload[0] == 4);
    side_effect(table, item);
    assert(table.values[0].payload[0] == 4);
    intervening(table, item);
    assert(table.values[0].payload[0] == 4);
    item.payload[0] = 67;
    join(table, item, false);
    assert(table.values[0].payload[0] == 67);
    join(table, item, true);
    assert(item.payload[0] == 67);
    return 0;
}
