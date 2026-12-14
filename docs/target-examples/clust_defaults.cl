interface Counter {
    fn read(self): i32;
    fn add(var self, amount: i32);

    fn advance(var self): i32 {
        self.add(2);
        return self.read();
    }
}

class Count: Counter {
    value: i32

    new(value: i32) {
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
    var count = Count.new(5);
    return count.advance();
}
