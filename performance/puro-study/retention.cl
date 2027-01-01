use core.bytes.{append_range, append_zeros};
use core.time.yield_now;

fn request(gate: shared i32): async i32 {
    let n: usize = 1048576;
    var packet: Array<u8> = [];
    packet.reserve(n);
    append_zeros(packet, n);
    packet.set(97, 77);
    packet.set(701, 23);
    var first: Array<u8> = [];
    append_range(first, packet, 97, 32);
    var second: Array<u8> = [];
    append_range(second, packet, 701, 64);
    gate.edit(x => { x += 1; });
    while gate.read(x => x) >= 0 { yield_now(); }
    assert(first.at(0) == 77 && second.at(0) == 23);
    // LATE_READ
    return first.at(0) as i32 + (second.at(0) as i32);
}

fn main(): async i32 {
    let gate = shared 0;
    let task0 = spawn(request(gate));
    while gate.read(x => x) != 1 { yield_now(); }
    // MEASURE
    gate.edit(x => { x = -1; });
    assert(task0.join() == 100);
    return 0;
}
