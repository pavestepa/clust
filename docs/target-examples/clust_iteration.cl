class Item {
    pub value: i32
    new(value: i32) { self.value = value; }
    drop() { println(self.value); }
}

fn main(): i32 {
    var values: Array<i32> = [];
    values.push(1);
    values.push(2);
    values.push(3);
    values[1] = 4;
    var total = 0;
    for value in values {
        if value == 1 { continue; }
        total += value;
        if value == 3 { break; }
    }
    assert(values[1] == 4);
    var items: Array<Item> = [];
    items.push(Item.new(8));
    items[0] = Item.new(9);
    for item in items { total += item.value; }
    let text: string = "aé中🌍";
    assert(text.len() == 10);
    assert(text.slice(1, 3) == "é");
    assert(text.slice(3, 6) == "中");
    assert(text.slice(6, 10) == "🌍");
    assert(text[0] == 97);
    return total;
}
