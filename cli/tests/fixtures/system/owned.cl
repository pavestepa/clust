use core.memory.OwnedSlots;
use core.option.Option;

class Token {
    pub id: i32
    data: Array<i32>

    new(id: i32) {
        self.id = id;
        var row: Array<i32> = [id, id + 1];
        self.data = row;
    }

    drop() { assert(self.data[1] == self.id + 1); }
}

fn main(): i32 {
    var src = OwnedSlots<Token>.new(16);
    var dst = OwnedSlots<Token>.new(8);
    var round: i32 = 0;
    while round < 4096 {
        var i: i32 = 0;
        while i < 16 {
            src.initialize(Token.new(round + i));
            i += 1;
        }
        while dst.move_last_from(src) {}
        assert(dst.len() == 8);
        assert(src.len() == 8);
        assert(dst.drop_last());
        let top = match dst.take() {
            Option.Some(t) => t.id,
            Option.None => -1,
        };
        assert(top == round + 9);
        src.drop_all();
        dst.drop_all();
        round += 1;
    }
    return 42;
}
