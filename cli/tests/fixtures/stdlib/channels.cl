use core.sync.{Channel, Sender, Receiver, channel, Send, Received, select_receive, CLOSED, WOULD_BLOCK};
use core.result.Result;

class Message {
    pub id: i32

    new(id: i32) { self.id = id; }
    drop() { println(self.id); }
}

fn rejected_and_dropped() {
    let queue = Channel<Message>.new(1);
    assert(queue.capacity() == 1);
    queue.try_send(Message.new(1));
    match queue.try_send(Message.new(2)) {
        Send.Full(item) => { assert(item.id == 2); },
        Send.Sent => { assert(false); },
        Send.Closed(item) => { assert(false); },
    };
    queue.close();
    queue.close();
    assert(queue.is_closed());
    match queue.try_send(Message.new(3)) {
        Send.Closed(item) => { assert(item.id == 3); },
        Send.Sent => { assert(false); },
        Send.Full(item) => { assert(false); },
    };
    match queue.try_receive() {
        Result.Ok(item) => { assert(item.id == 1); },
        Result.Err(code) => { assert(false); },
    };
    assert(queue.len() == 0);
    match queue.try_receive() {
        Result.Ok(item) => { assert(false); },
        Result.Err(code) => { assert(code == CLOSED); },
    };
}

fn orphan(): Sender<Message> {
    let (writer, reader) = channel<Message>(2);
    writer.try_send(Message.new(4));
    return writer;
}

fn reader_only(): Receiver<i32> {
    let (writer, reader) = channel<i32>(2);
    let other = writer.clone();
    writer.try_send(11);
    other.try_send(22);
    return reader;
}

fn wait_send(queue: Channel<Message>): async {
    queue.send(Message.new(7));
    assert(false);
}

fn wait_receive(queue: Channel<Message>): async {
    queue.receive();
    assert(false);
}

fn cancel_waiters(): async {
    let queue = Channel<Message>.new(1);
    let empty = spawn(wait_receive(queue));
    yield_now();
    empty.cancel();
    queue.send(Message.new(6));
    let full = spawn(wait_send(queue));
    yield_now();
    assert(!full.is_finished());
    full.cancel();
    assert(queue.len() == 1);
    queue.close();
}

fn choose(): async {
    let (a, first) = channel<Message>(1);
    let (b, second) = channel<Message>(1);
    a.send(Message.new(8));
    b.send(Message.new(9));
    match select_receive(first, second) {
        Received.First(item) => { assert(item.id == 8); },
        Received.Second(item) => { assert(false); },
        Received.FirstClosed => { assert(false); },
        Received.SecondClosed => { assert(false); },
    };
    assert(first.len() == 0 && second.len() == 1);
}

fn producer(writer: Sender<i32>, start: i32): async {
    var i = 0;
    while i < 32 {
        writer.send(start + i);
        i += 1;
    }
}

fn concurrent(): async {
    let (a, reader) = channel<i32>(3);
    let b = a.clone();
    match reader.try_receive() {
        Result.Err(code) => { assert(code == WOULD_BLOCK); },
        Result.Ok(n) => { assert(false); },
    };
    let left = spawn(producer(a, 0));
    let right = spawn(producer(b, 100));
    var low = 0;
    var high = 100;
    while low + high < 164 {
        let n = core.result.unwrap_or(reader.receive(), -1);
        if n < 100 { assert(n == low); low += 1; }
        else { assert(n == high); high += 1; }
    }
    left.join();
    right.join();
    assert(low == 32 && high == 132);
}

fn main(): async i32 {
    rejected_and_dropped();
    let writer = orphan();
    assert(writer.is_closed());
    writer.send(Message.new(5));
    let reader = reader_only();
    assert(reader.is_closed());
    assert(core.result.unwrap_or(reader.receive(), 0) == 11);
    assert(core.result.unwrap_or(reader.receive(), 0) == 22);
    assert(core.result.is_err(reader.receive()));
    cancel_waiters();
    choose();
    concurrent();
    return 0;
}
