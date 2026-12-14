// The mutating access is scoped to the call by COLI.
class Cell {
    pub value: i32
    new(value: i32) { self.value = value; }
    pub fn set(var self, value: i32) { self.value = value; }
}

fn main(): i32 {
    var cell = Cell.new(3);
    cell.set(7);
    return cell.value;
}
