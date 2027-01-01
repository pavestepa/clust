// The key and byte fields occupy different positions from the Todo model.
class Entry {
    pub active: bool
    pub key: usize
    pub data: Array<u8>
    pub extra: Array<u8>
    new(key: usize, bytes: Array<u8>) {
        self.active = false;
        self.key = key;
        self.data = bytes.copy();
        let other: Array<u8> = [44];
        self.extra = other;
    }
    pub fn replace(var self, bytes: Array<u8>) { self.data = bytes.copy(); }
    pub fn set_active(var self, value: bool) { self.active = value; }
    pub fn move_key(var self, value: usize) { self.key = value; }
}

class Table {
    pub backup: Array<Entry>
    pub rows: Array<Entry>
    new(value: u8) {
        let start: Array<u8> = [value, 2, 3];
        let second: Array<u8> = [90, 8, 7];
        let empty: Array<u8> = [];
        var backup: Array<Entry> = [];
        backup.push(Entry.new(0, second));
        self.backup = backup;
        var rows: Array<Entry> = [];
        rows.push(Entry.new(0, start));
        rows.push(Entry.new(1, second));
        rows.push(Entry.new(2, empty));
        self.rows = rows;
    }
    pub fn fetch(self, var item: Entry) {
        let saved = self.rows[item.key];
        item.replace(saved.data);
        item.set_active(saved.active);
    }
    pub fn save(var self, item: Entry) {
        var saved = self.rows[item.key];
        saved.replace(item.data);
        saved.set_active(item.active);
    }
    pub fn save_previous(var self, item: Entry) {
        var saved = self.rows[item.key - 1];
        saved.replace(item.data);
    }
    pub fn save_backup(var self, item: Entry) {
        var saved = self.backup[item.key];
        saved.replace(item.data);
    }
    pub fn save_other_field(var self, item: Entry) {
        var saved = self.rows[item.key];
        saved.replace(item.extra);
    }
    pub fn save_with_effect(var self, item: Entry) {
        var saved = self.rows[item.key];
        saved.data[0] = 100;
        saved.replace(item.data);
    }
}

// Both proven calls should reuse one private variant.
fn toggle(var table: Table, var item: Entry, value: bool) {
    table.fetch(item);
    item.set_active(value);
    table.save(item);
}
fn refresh(var table: Table, var item: Entry) {
    table.fetch(item);
    table.save(item);
}

fn edit(var table: Table, var item: Entry) {
    table.fetch(item);
    item.data[0] = 55;
    table.save(item);
}
fn redirect(var table: Table, var item: Entry) {
    table.fetch(item);
    item.move_key(1);
    table.save(item);
}
fn other_row(var table: Table, var item: Entry) {
    table.fetch(item);
    table.save_previous(item);
}
fn other_store(var table: Table, var second: Table, var item: Entry) {
    table.fetch(item);
    second.save(item);
}
fn other_array(var table: Table, var item: Entry) {
    table.fetch(item);
    table.save_backup(item);
}
fn other_field(var table: Table, var item: Entry) {
    table.fetch(item);
    table.save_other_field(item);
}
fn other_item(var table: Table, var item: Entry, second: Entry) {
    table.fetch(item);
    table.save(second);
}
fn side_effect(var table: Table, var item: Entry) {
    table.fetch(item);
    table.save_with_effect(item);
}
fn corrupt(var table: Table) { table.rows[0].data[0] = 77; }
fn intervening(var table: Table, var item: Entry) {
    table.fetch(item);
    corrupt(table);
    table.save(item);
}
fn join(var table: Table, var item: Entry, read: bool) {
    if read { table.fetch(item); }
    table.save(item);
}

fn main(): i32 {
    let empty: Array<u8> = [];
    var table = Table.new(10);
    var item = Entry.new(0, empty);
    toggle(table, item, true);
    assert(item.active && table.rows[0].active && item.data[0] == 10);
    item.data[0] = 99;
    assert(table.rows[0].data[0] == 10);
    table.rows[0].data.reserve(32);
    assert(table.rows[0].data.capacity() >= 32);
    toggle(table, item, false);
    assert(!item.active && !table.rows[0].active && item.data[0] == 10);
    assert(table.rows[0].data.capacity() == 3 && item.data.capacity() == 3);
    item.move_key(2);
    table.rows[2].data.reserve(16);
    refresh(table, item);
    assert(table.rows[2].data.capacity() == 0 && item.data.len() == 0);
    var long: Array<u8> = [];
    while long.len() < 300 { long.push(4); }
    table.rows[2].replace(long);
    refresh(table, item);
    item.data[299] = 5;
    assert(table.rows[2].data[299] == 4 && item.data.capacity() == 300);
    item.move_key(0);
    edit(table, item);
    assert(table.rows[0].data[0] == 55);
    redirect(table, item);
    assert(table.rows[1].data[0] == 55);
    table.rows[1].data[0] = 56;
    other_row(table, item);
    assert(table.rows[0].data[0] == 56);
    item.move_key(0);
    var second = Table.new(33);
    other_store(table, second, item);
    assert(second.rows[0].data[0] == 56);
    other_array(table, item);
    assert(table.backup[0].data[0] == 56);
    other_field(table, item);
    assert(table.rows[0].data[0] == 44);
    let alternative = Entry.new(0, long);
    other_item(table, item, alternative);
    assert(table.rows[0].data[0] == 4);
    side_effect(table, item);
    assert(table.rows[0].data[0] == 4);
    intervening(table, item);
    assert(table.rows[0].data[0] == 4);
    item.data[0] = 67;
    join(table, item, false);
    assert(table.rows[0].data[0] == 67);
    join(table, item, true);
    assert(item.data[0] == 67);
    return 0;
}
