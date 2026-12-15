class Counter {
    value: i32
    new (value: i32) {
        self.value = value;
    }
    pub fn read(self): i32 {
        return self.value;
    }
    pub fn add(var self, amount: i32): () {
        self.value += amount;
    }
}
fn main(): i32 {
    let counter = Counter.new(2);
    var counter;
    counter.add(3);
    return counter.read();
}
