use core.sync.{channel, Sender};
use core.time.{Instant, instant};
use core.result.Result;

const PER_PRODUCER: usize = 4096;
const TOTAL: usize = 16384;

[Copy] struct Message {
    pub producer: usize
    pub index: usize
    pub start: Instant

    new(producer: usize, index: usize, start: Instant) {
        self.producer = producer;
        self.index = index;
        self.start = start;
    }
}

fn now(): Instant {
    return match instant() {
        Result.Ok(value) => value,
        Result.Err(code) => { assert(false); return Instant.new(0); },
    };
}

fn elapsed(start: Instant): u64 {
    return match start.elapsed() {
        Result.Ok(duration) => duration.as_nanos(),
        Result.Err(code) => { assert(false); return 0; },
    };
}

fn compare(a: u64, b: u64): i32 {
    if a < b { return -1; }
    if a > b { return 1; }
    return 0;
}

fn produce(writer: Sender<Message>, producer: usize): async {
    var index: usize = 0;
    while index < PER_PRODUCER {
        writer.send(Message.new(producer, index, now()));
        index += 1;
    }
}

fn main(): async i32 {
    let (writer, reader) = channel<Message>(64);
    var counts: {usize; 4} = {0, 0, 0, 0};
    var latency: Array<u64> = [];
    latency.reserve(TOTAL);
    let start = now();
    let a = spawn(produce(writer, 0));
    let b = spawn(produce(writer, 1));
    let c = spawn(produce(writer, 2));
    let d = spawn(produce(writer, 3));
    while latency.len() < TOTAL {
        let item = core.result.unwrap_or(reader.receive(), Message.new(4, 0, start));
        assert(item.producer < 4);
        assert(counts[item.producer] == item.index);
        counts[item.producer] += 1;
        latency.push(elapsed(item.start));
    }
    a.join();
    b.join();
    c.join();
    d.join();
    let total_ns = elapsed(start);
    assert(reader.len() == 0);
    var i: usize = 0;
    while i < 4 {
        assert(counts[i] == PER_PRODUCER);
        i += 1;
    }
    core.sort.sort_by(latency, compare);
    println(total_ns);
    println(latency.at((TOTAL * 99 + 99) / 100 - 1));
    return 0;
}
