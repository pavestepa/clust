use core.net.{Address, Listener, ip, unix, resolve, listen_at, dial, bind_datagram};
use core.result.{Result, is_err, is_ok, unwrap_or};
use core.string.String;

fn waiting(listener: Listener): async i32 {
    return match listener.accept(0) {
        Result.Ok(_) => 1,
        Result.Err(e) => e,
    };
}

fn streams(address: Address): async i32 {
    let listener = match listen_at(address) {
        Result.Ok(l) => l,
        Result.Err(e) => { return e; },
    };
    let bound = match listener.local_addr() {
        Result.Ok(a) => a,
        Result.Err(e) => { return e; },
    };
    assert(bound.family == address.family);
    assert(is_err(listen_at(bound)));
    match listener.accept(5) {
        Result.Err(e) => { assert(e == core.net.TIMED_OUT); },
        Result.Ok(_) => { return 1; },
    };
    let task = spawn(waiting(listener));
    sleep_millis(5);
    task.cancel();
    let client = match dial(bound, 2000) {
        Result.Ok(s) => s,
        Result.Err(e) => { return e; },
    };
    var client;
    let server = match listener.accept(2000) {
        Result.Ok(s) => s,
        Result.Err(e) => { return e; },
    };
    var server;
    let peer = match client.peer_addr() {
        Result.Ok(a) => a,
        Result.Err(e) => { return e; },
    };
    assert(peer.family == bound.family && peer.port == bound.port);
    var buf = core.io.buffer(8);
    server.set_timeout(5);
    match server.read(buf) {
        Result.Err(e) => { assert(e == core.net.TIMED_OUT); },
        Result.Ok(_) => { return 2; },
    };
    server.set_timeout(2000);
    // Keep a single unconsumed write below the smaller Unix socket buffer.
    let length: usize = if address.family == 1 { 100 } else { 9001 };
    var data = core.io.buffer(length);
    data[length - 1] = 77;
    assert(is_err(client.write_range(data, length - 1, 2)));
    assert(is_ok(client.write_all(data)));
    assert(is_ok(client.shutdown_write()));
    let got = match server.read_exact(length) {
        Result.Ok(d) => d,
        Result.Err(e) => { return e; },
    };
    assert(got.at(length - 1) == 77);
    assert(unwrap_or(server.read(buf), 1) == 0);
    assert(is_err(server.read_exact(1)));
    assert(unwrap_or(server.write_range(data, length - 1, 1), 0) == 1);
    assert(unwrap_or(client.read(buf), 0) == 1 && buf.at(0) == 77);
    listener.close();
    listener.close();
    assert(is_err(listener.accept(10)));
    return 0;
}

fn packets(source: Address, destination: Address): async i32 {
    let a = match bind_datagram(source) {
        Result.Ok(socket) => socket,
        Result.Err(e) => { return e; },
    };
    let b = match bind_datagram(destination) {
        Result.Ok(socket) => socket,
        Result.Err(e) => { return e; },
    };
    let dest = match b.local_addr() {
        Result.Ok(addr) => addr,
        Result.Err(e) => { return e; },
    };
    var buf = core.io.buffer(3);
    assert(is_err(b.receive_from(buf, 5)));
    let large: Array<u8> = [1, 2, 3, 4];
    assert(unwrap_or(a.send_to(large, dest, 500), 0) == 4);
    match b.receive_from(buf, 500) {
        Result.Err(e) => { assert(e == core.net.TRUNCATED); },
        Result.Ok(_) => { return 1; },
    };
    let empty: Array<u8> = [];
    assert(unwrap_or(a.send_to(empty, dest, 500), 1) == 0);
    let (n, sender) = match b.receive_from(buf, 500) {
        Result.Ok(pair) => pair,
        Result.Err(e) => { return e; },
    };
    assert(n == 0 && sender.family == source.family);
    let msg: Array<u8> = [9, 8, 7];
    assert(unwrap_or(b.send_to(msg, sender, 500), 0) == 3);
    let (size, origin) = match a.receive_from(buf, 500) {
        Result.Ok(pair) => pair,
        Result.Err(e) => { return e; },
    };
    assert(size == 3 && buf.at(2) == 7 && origin.port == dest.port);
    return 0;
}

fn main(): async i32 {
    let v4 = Address.new(4, String.new("127.0.0.1"), 0);
    let v6 = Address.new(6, String.new("::1"), 0);
    assert(is_err(ip(String.new("256.0.0.1"), 80)));
    assert(is_err(ip(v6.host, 65536)));
    assert(is_err(resolve(String.new(""), 80, 1000)));
    let addresses = match resolve(String.new("localhost"), 1234, 2000) {
        Result.Ok(items) => items,
        Result.Err(_) => { return 1; },
    };
    assert(addresses.len() > 0 && addresses.at(0).port == 1234);
    assert(streams(v4) == 0);
    assert(streams(v6) == 0);
    let local = unix(String.new("test-stream.sock"));
    assert(streams(local) == 0);
    assert(streams(local) == 0);
    assert(packets(v4, v4) == 0);
    assert(packets(v6, v6) == 0);
    assert(packets(unix(String.new("sender.sock")), unix(String.new("receiver.sock"))) == 0);
    return 0;
}
