class Counter {
    pub value: i32

    new (initial: i32) {
        self.value = initial;
    }

    pub fn increment(var self) {
        self.value += 1;
    }

    pub fn read(self): i32 {
        return self.value;
    }

    drop() {
        self.value = 0;
    }
}

[Clone]
class Number {
    pub value: i32

    new (initial: i32) {
        self.value = initial;
    }
}

fn relay(counter: Counter): Counter {
    return counter;
}

fn main(): i32 {
    var counter = Counter.new(3);
    counter.increment();
    let moved = relay(counter);
    let original = Number.new(5);
    var independent = original;
    independent.value = 9;
    assert(original.value == 5);
    return moved.read() + original.value + independent.value;
}
