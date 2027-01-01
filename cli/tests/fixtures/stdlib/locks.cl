use core.sync.{Mutex, RwLock, AtomicI64, AtomicBool};
use core.result.Result;

class Counter {
    pub value: i32

    new() { self.value = 0; }
    drop() { println(self.value); }
}

fn increment(var counter: Counter) { counter.value += 1; }
fn verify(counter: Counter) { assert(counter.value == 2); }

fn edit(counter: Mutex<Counter>, total: AtomicI64): async {
    var i = 0;
    while i < 20 {
        counter.lock(increment);
        total.fetch_add(1);
        yield_now();
        i += 1;
    }
}

fn main(): async i32 {
    let cell = AtomicI64.new(0);
    let counter = Mutex<Counter>.new(Counter.new());
    let first = spawn(edit(counter, cell));
    let second = spawn(edit(counter, cell));
    first.join();
    second.join();
    assert(cell.load() == 40);
    let alias = counter.clone();
    assert(alias.try_lock(increment));
    counter.lock(increment);
    let rw = RwLock<Counter>.new(Counter.new());
    assert(rw.try_write(increment));
    rw.write(increment);
    assert(rw.try_read(verify));
    rw.read(verify);

    let snapshot = cell.clone();
    assert(cell.swap(7) == 40 && snapshot.load() == 40);
    assert(core.result.unwrap_or(cell.compare_exchange(7, 9), 0) == 7);
    match cell.compare_exchange(7, 12) {
        Result.Ok(n) => { assert(false); },
        Result.Err(n) => { assert(n == 9); },
    };
    assert(cell.fetch_sub(2) == 9);
    assert(cell.fetch_and(3) == 7);
    assert(cell.fetch_or(4) == 3);
    assert(cell.fetch_xor(2) == 7);
    assert(cell.load() == 5);
    cell.store(9223372036854775807);
    assert(cell.fetch_add(1) == 9223372036854775807);
    assert(cell.load() < 0);

    let flag = AtomicBool.new(false);
    assert(!flag.fetch_or(true));
    assert(flag.fetch_and(false));
    assert(!flag.fetch_xor(true));
    assert(flag.swap(false));
    assert(core.result.is_err(flag.compare_exchange(true, false)));
    flag.store(true);
    assert(flag.load());
    return 0;
}
