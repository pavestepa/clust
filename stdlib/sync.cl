// Private compiler intrinsic. Only the bundled definition may transfer a
// complete vector descriptor. An evaluator without the native ABI must trap.
fn exchange<T>(var slot: Array<T>, id: u64, op: i32): i32 {
    assert(false);
    return -1;
}

use core.result.Result;
use core.option.Option;

pub const CLOSED: i32 = -15;
pub const WOULD_BLOCK: i32 = -12;

// Operation tags shared with runtime/clust/sync.c.
const SEND: i32 = 1;
const RECEIVE: i32 = 2;
const WRITE: i32 = 3;
const READ: i32 = 5;
const CLOSE: i32 = 1;
const LENGTH: i32 = 2;
const IS_CLOSED: i32 = 3;
const DETACH: i32 = 4;
const RELEASE: i32 = 5;
const ATTACH: i32 = 6;
const CAPACITY: i32 = 7;

extern "C" {
    fn clust_std_state_v1(capacity: usize): u64;
    fn clust_std_control_v1(id: u64, op: i32, role: i32): usize;
    fn clust_std_atomic_new_v1(initial: i64): u64;
    fn clust_std_atomic_v1(id: u64, op: i32, value: i64, next: i64): i64;
}

fn state(capacity: usize): u64 {
    assert(capacity > 0);
    unsafe* {
        let id = clust_std_state_v1(capacity);
        assert(id != 0);
        return id;
    }
}

fn control(id: u64, op: i32, role: i32): usize {
    unsafe* { return clust_std_control_v1(id, op, role); }
}

// A rejected send always returns ownership to the caller.
pub enum Send<T> {
    Sent,
    Full(T),
    Closed(T),
}

fn rejected<T>(var slot: Array<T>, status: i32): Send<T> {
    if status == WOULD_BLOCK {
        return match slot.pop() { Option.Some(item) => Send.Full(item), Option.None => Send.Sent, };
    }
    return match slot.pop() { Option.Some(item) => Send.Closed(item), Option.None => Send.Sent, };
}

fn take<T>(var slot: Array<T>): Result<T, i32> {
    return match slot.pop() {
        Option.Some(item) => Result.Ok(item),
        Option.None => Result.Err(CLOSED),
    };
}

// A pending send owns one initialized vector. No reference into an async
// frame is retained by the queue, including while a producer is suspended.
class Endpoint<T> {
    id: u64
    role: i32

    new(id: u64, role: i32) {
        self.id = id;
        self.role = role;
    }

    pub clone(self): Endpoint<T> { return self.attach(self.role); }

    pub attach(self, role: i32): Endpoint<T> {
        control(self.id, ATTACH, role);
        return Endpoint<T>.new(self.id, role);
    }

    pub close(self) { control(self.id, CLOSE, 0); }
    pub capacity(self): usize { return control(self.id, CAPACITY, 0); }
    pub len(self): usize { return control(self.id, LENGTH, 0); }
    pub is_closed(self): bool { return control(self.id, IS_CLOSED, 0) != 0; }

    pub try_send(self, item: T): Send<T> {
        var slot: Array<T> = [];
        slot.push(item);
        let rc = exchange(slot, self.id, SEND);
        if rc == 0 { return Send.Sent; }
        return rejected(slot, rc);
    }

    pub send(self, item: T): async Send<T> {
        var slot: Array<T> = [];
        slot.push(item);
        var rc = exchange(slot, self.id, SEND);
        if rc == WOULD_BLOCK {
            yield_now();
            rc = exchange(slot, self.id, SEND);
        }
        while rc == WOULD_BLOCK {
            sleep_millis(1);
            rc = exchange(slot, self.id, SEND);
        }
        if rc == 0 { return Send.Sent; }
        return rejected(slot, rc);
    }

    pub try_receive(self): Result<T, i32> {
        var slot: Array<T> = [];
        let rc = exchange(slot, self.id, RECEIVE);
        if rc != 0 { return Result.Err(rc); }
        return take(slot);
    }

    pub receive(self): async Result<T, i32> {
        var slot: Array<T> = [];
        var rc = exchange(slot, self.id, RECEIVE);
        if rc == WOULD_BLOCK {
            yield_now();
            rc = exchange(slot, self.id, RECEIVE);
        }
        while rc == WOULD_BLOCK {
            sleep_millis(1);
            rc = exchange(slot, self.id, RECEIVE);
        }
        if rc != 0 { return Result.Err(rc); }
        return take(slot);
    }

    drop() {
        var remaining = control(self.id, DETACH, self.role);
        // Release the state before invoking any application destructors.
        // Clust's normal array cleanup handles a fault in an element drop.
        var pending: Array<T> = [];
        while remaining != 0 {
            var slot: Array<T> = [];
            exchange(slot, self.id, RECEIVE);
            match slot.pop() {
                Option.Some(item) => { pending.push(item); },
                Option.None => { assert(false); },
            };
            remaining -= 1;
        }
        control(self.id, RELEASE, 0);
    }
}

pub class Channel<T> {
    link: Endpoint<T>

    new(capacity: usize) { self.link = Endpoint<T>.new(state(capacity), 3); }
    pub sender(self): Sender<T> { return Sender<T>.new(self.link.attach(1)); }
    pub receiver(self): Receiver<T> { return Receiver<T>.new(self.link.attach(2)); }
    pub capacity(self): usize { return self.link.capacity(); }
    pub len(self): usize { return self.link.len(); }
    pub is_closed(self): bool { return self.link.is_closed(); }
    pub close(self) { self.link.close(); }
    pub try_send(self, item: T): Send<T> { return self.link.try_send(item); }
    pub send(self, item: T): async Send<T> { return self.link.send(item); }
    pub try_receive(self): Result<T, i32> { return self.link.try_receive(); }
    pub receive(self): async Result<T, i32> { return self.link.receive(); }
}

pub class Sender<T> {
    link: Endpoint<T>

    new(link: Endpoint<T>) { self.link = link; }
    pub clone(self): Sender<T> { return Sender<T>.new(self.link.attach(1)); }
    pub is_closed(self): bool { return self.link.is_closed(); }
    pub close(self) { self.link.close(); }
    pub try_send(self, item: T): Send<T> { return self.link.try_send(item); }
    pub send(self, item: T): async Send<T> { return self.link.send(item); }
}

pub class Receiver<T> {
    link: Endpoint<T>

    new(link: Endpoint<T>) { self.link = link; }
    pub clone(self): Receiver<T> { return Receiver<T>.new(self.link.attach(2)); }
    pub is_closed(self): bool { return self.link.is_closed(); }
    pub close(self) { self.link.close(); }
    pub capacity(self): usize { return self.link.capacity(); }
    pub len(self): usize { return self.link.len(); }
    pub try_receive(self): Result<T, i32> { return self.link.try_receive(); }
    pub receive(self): async Result<T, i32> { return self.link.receive(); }
}

pub fn channel<T>(capacity: usize): (Sender<T>, Receiver<T>) {
    let queue = Channel<T>.new(capacity);
    return (queue.sender(), queue.receiver());
}

// Unlike a race between two already started tasks, this operation only
// removes a message from the chosen queue. Closure is also a ready event.
pub enum Received<T> {
    First(T),
    FirstClosed,
    Second(T),
    SecondClosed,
}

fn first<T>(item: T): Received<T> { return Received.First(item); }
fn second<T>(item: T): Received<T> { return Received.Second(item); }

pub fn select_receive<T>(left: Receiver<T>, right: Receiver<T>): async Received<T> {
    while true {
        match left.try_receive() {
            Result.Ok(item) => { return first(item); },
            Result.Err(code) => {
                if code != WOULD_BLOCK { return Received.FirstClosed; }
            },
        };
        match right.try_receive() {
            Result.Ok(item) => { return second(item); },
            Result.Err(code) => {
                if code != WOULD_BLOCK { return Received.SecondClosed; }
            },
        };
        sleep_millis(1);
    }
}

// A lease never escapes the callback or crosses a suspension point.
// Its destructor also runs on a Clust fault in the callback.
class Lease<T> {
    id: u64
    mode: i32
    values: Array<T>

    new(id: u64, mode: i32) {
        var values: Array<T> = [];
        let rc = exchange(values, id, mode);
        self.id = id;
        self.mode = if rc == 0 { mode } else { 0 };
        self.values = values;
    }

    pub acquired(self): bool { return self.mode != 0; }

    pub write(var self, action: (var T) => ()) {
        apply_write(self.values[0], action);
    }

    pub read(self, action: (T) => ()) {
        apply_read(self.values.at(0), action);
    }

    drop() {
        if self.mode != 0 { exchange(self.values, self.id, self.mode + 1); }
    }
}

fn apply_write<T>(var value: T, action: (var T) => ()) { action(value); }
fn apply_read<T>(value: T, action: (T) => ()) { action(value); }

class Cell<T> {
    owner: Endpoint<T>
    id: u64

    new(value: T) {
        let id = state(1);
        var slot: Array<T> = [];
        slot.push(value);
        let rc = exchange(slot, id, SEND);
        assert(rc == 0);
        self.owner = Endpoint<T>.new(id, 3);
        self.id = id;
    }

    pub try_write(self, action: (var T) => ()): bool {
        var lease = Lease<T>.new(self.id, WRITE);
        if !lease.acquired() { return false; }
        lease.write(action);
        return true;
    }

    pub try_read(self, action: (T) => ()): bool {
        let lease = Lease<T>.new(self.id, READ);
        if !lease.acquired() { return false; }
        lease.read(action);
        return true;
    }
}

pub class Mutex<T> {
    cell: Cell<T>

    new(value: T) { self.cell = Cell<T>.new(value); }

    pub try_lock(self, action: (var T) => ()): bool {
        return self.cell.try_write(action);
    }

    pub lock(self, action: (var T) => ()): async {
        while !self.try_lock(action) { sleep_millis(1); }
    }
}

pub class RwLock<T> {
    cell: Cell<T>

    new(value: T) { self.cell = Cell<T>.new(value); }

    pub try_read(self, action: (T) => ()): bool {
        return self.cell.try_read(action);
    }

    pub try_write(self, action: (var T) => ()): bool {
        return self.cell.try_write(action);
    }

    pub read(self, action: (T) => ()): async {
        while !self.try_read(action) { sleep_millis(1); }
    }

    pub write(self, action: (var T) => ()): async {
        while !self.try_write(action) { sleep_millis(1); }
    }
}

// Cloning an atomic creates an independent snapshot. Linked tasks borrow
// the same cell by passing the owner as an ordinary read-only argument.
pub class AtomicI64 {
    id: u64

    new(initial: i64) {
        unsafe* {
            self.id = clust_std_atomic_new_v1(initial);
            assert(self.id != 0);
        }
    }

    apply(self, op: i32, value: i64, next: i64): i64 {
        unsafe* { return clust_std_atomic_v1(self.id, op, value, next); }
    }

    pub clone(self): AtomicI64 { return AtomicI64.new(self.load()); }
    pub load(self): i64 { return self.apply(1, 0, 0); }
    pub store(self, value: i64) { self.apply(2, value, 0); }
    pub swap(self, value: i64): i64 { return self.apply(3, value, 0); }

    pub compare_exchange(self, expected: i64, next: i64): Result<i64, i64> {
        let old = self.apply(4, expected, next);
        if old == expected { return Result.Ok(old); }
        return Result.Err(old);
    }

    pub fetch_add(self, value: i64): i64 { return self.apply(5, value, 0); }
    pub fetch_sub(self, value: i64): i64 { return self.apply(6, value, 0); }
    pub fetch_and(self, value: i64): i64 { return self.apply(7, value, 0); }
    pub fetch_or(self, value: i64): i64 { return self.apply(8, value, 0); }
    pub fetch_xor(self, value: i64): i64 { return self.apply(9, value, 0); }

    drop() { self.apply(0, 0, 0); }
}

fn bit(value: bool): i64 { return if value { 1 } else { 0 }; }

pub class AtomicBool {
    cell: AtomicI64

    new(initial: bool) { self.cell = AtomicI64.new(bit(initial)); }

    pub load(self): bool { return self.cell.load() != 0; }
    pub store(self, value: bool) { self.cell.store(bit(value)); }
    pub swap(self, value: bool): bool { return self.cell.swap(bit(value)) != 0; }
    pub compare_exchange(self, expected: bool, next: bool): Result<bool, bool> {
        return match self.cell.compare_exchange(bit(expected), bit(next)) {
            Result.Ok(old) => Result.Ok(old != 0),
            Result.Err(old) => Result.Err(old != 0),
        };
    }
    pub fetch_and(self, value: bool): bool { return self.cell.fetch_and(bit(value)) != 0; }
    pub fetch_or(self, value: bool): bool { return self.cell.fetch_or(bit(value)) != 0; }
    pub fetch_xor(self, value: bool): bool { return self.cell.fetch_xor(bit(value)) != 0; }
}
