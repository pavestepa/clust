// The host provides one complete packet and a private destination. The
// transformed packet keeps the payload and appends a one-byte terminator.
use core.bytes.{append_range, append_zeros};

extern "C" fn acquire(ticket: i64, var packet: Array<u8>): i32;
extern "C" fn publish(ticket: i64, packet: Array<u8>): i32;

fn transform(packet: Array<u8>, var reply: Array<u8>) {
    append_range(reply, packet, 0, packet.len());
    reply.push(0);
}

pub extern "C" fn relay(ticket: i64, count: usize): i32 {
    var packet: Array<u8> = [];
    packet.reserve(count);
    append_zeros(packet, count);
    unsafe* { acquire(ticket, packet); }
    var reply: Array<u8> = [];
    reply.reserve(count + 1);
    transform(packet, reply);
    unsafe* { publish(ticket, reply); }
    return 1;
}
