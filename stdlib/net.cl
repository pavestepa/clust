use core.result.Result;

#[link("c")]
extern "C" fn close(fd: i32): i32;

// The descriptor is private and is acquired only after its owner exists.
// Kind 0 is closed, 1 is a listener, and 2 is a connected stream.
pub class TcpSocket {
    descriptor: i32
    kind: u8
    port: u16

    new() {
        self.descriptor = -1;
        self.kind = 0;
        self.port = 0;
    }

    pub bind(var self, address: {u8; 4}, port: u16): async Result<(), i32> {
        if self.kind != 0 { return Result.Err(-1); }
        unsafe* {
            let (fd, bound_port) = tcp_listen(address, port);
            if fd < 0 { return Result.Err(fd); }
            self.descriptor = fd;
            self.kind = 1;
            self.port = bound_port;
        }
        return Result.Ok(());
    }

    // The bound listener port, or zero when this is not a listener.
    pub local_port(self): u16 { return self.port; }

    pub connect(var self, address: {u8; 4}, port: u16): async Result<(), i32> {
        if self.kind != 0 { return Result.Err(-1); }
        unsafe* {
            let fd = tcp_connect(address, port);
            if fd < 0 { return Result.Err(fd); }
            self.descriptor = fd;
            self.kind = 2;
        }
        return Result.Ok(());
    }

    pub accept(self): async Result<TcpSocket, i32> {
        if self.kind != 1 { return Result.Err(-1); }
        var stream = TcpSocket.new();
        unsafe* {
            let fd = tcp_accept(self.descriptor);
            if fd < 0 { return Result.Err(fd); }
            stream.descriptor = fd;
            stream.kind = 2;
        }
        return Result.Ok(stream);
    }

    pub receive(self, count: usize): async Result<(usize, {u8; 4096}), i32> {
        if self.kind != 2 { return Result.Err(-1); }
        unsafe* {
            let (received, bytes) = socket_read_block(self.descriptor, count);
            if received < 0 { return Result.Err(received); }
            return Result.Ok((received as usize, bytes));
        }
    }

    // Assemble exactly count bytes. EOF before the requested count is an error.
    pub receive_exact(self, count: usize): async Result<{u8; 4096}, i32> {
        let first = match self.receive(count) {
            Result.Ok(block) => block,
            Result.Err(err) => { return Result.Err(err); },
        };
        if first.0 == count { return Result.Ok(first.1); }
        if first.0 == 0 || first.0 > count { return Result.Err(-1); }
        var bytes = first.1.copy();
        var cursor = first.0;
        while cursor < count {
            let block = match self.receive(count - cursor) {
                Result.Ok(value) => value,
                Result.Err(err) => { return Result.Err(err); },
            };
            if block.0 == 0 || block.0 > count - cursor { return Result.Err(-1); }
            var index: usize = 0;
            while index < block.0 {
                bytes[cursor + index] = block.1[index];
                index += 1;
            }
            cursor += block.0;
        }
        return Result.Ok(bytes);
    }

    pub send_range(self, bytes: {u8; 4096}, start: usize, count: usize): async Result<usize, i32> {
        if self.kind != 2 { return Result.Err(-1); }
        unsafe* {
            let sent = socket_write_block(self.descriptor, bytes, start, count);
            if sent < 0 { return Result.Err(sent); }
            return Result.Ok(sent as usize);
        }
    }

    pub send_all(self, bytes: {u8; 4096}, count: usize): async Result<(), i32> {
        if self.kind != 2 || count > 4096 { return Result.Err(-1); }
        var cursor: usize = 0;
        while cursor < count {
            let sent = match self.send_range(bytes, cursor, count - cursor) {
                Result.Ok(n) => n,
                Result.Err(err) => { return Result.Err(err); },
            };
            if sent == 0 || sent > count - cursor { return Result.Err(-1); }
            cursor += sent;
        }
        return Result.Ok(());
    }

    drop() {
        unsafe* { if self.descriptor >= 0 { close(self.descriptor); } }
    }
}

pub fn listen(address: {u8; 4}, port: u16): async Result<TcpSocket, i32> {
    var socket = TcpSocket.new();
    return match socket.bind(address, port) {
        Result.Ok(_) => Result.Ok(socket),
        Result.Err(err) => Result.Err(err),
    };
}

pub fn connect(address: {u8; 4}, port: u16): async Result<TcpSocket, i32> {
    var socket = TcpSocket.new();
    return match socket.connect(address, port) {
        Result.Ok(_) => Result.Ok(socket),
        Result.Err(err) => Result.Err(err),
    };
}

// General-purpose streams and datagrams use nonblocking POSIX calls.
// No buffer or Clust frame address is retained across a suspension.
use core.string.String;
use core.time.{Instant, Duration, instant};
use core.result.unwrap_or;
use core.utf8.{terminated, decode_range};

pub const UNIX: i32 = 1;
pub const IPV4: i32 = 4;
pub const IPV6: i32 = 6;
pub const TIMED_OUT: i32 = -16;
pub const LOOKUP_FAILED: i32 = -19;
pub const ADDRESS_IN_USE: i32 = -20;
pub const REFUSED: i32 = -21;
pub const TRUNCATED: i32 = -22;
pub const TLS_ERROR: i32 = -23;
pub const TLS_UNAVAILABLE: i32 = -24;
pub const UNEXPECTED_EOF: i32 = -25;
const AGAIN: i32 = -12;

extern "C" {
    fn clust_std_net_ip_v1(host: Array<u8>, var out: Array<u8>): i32;
    fn clust_std_dns_start_v1(host: Array<u8>): u64;
    fn clust_std_dns_next_v1(job: u64, index: usize, var out: Array<u8>): i32;
    fn clust_std_dns_drop_v1(job: u64);
    fn clust_std_net_new_v1(): u64;
    fn clust_std_net_ctl_v1(id: u64, op: i32): i32;
    fn clust_std_net_open_v1(id: u64, kind: i32, family: i32, host: Array<u8>, port: i32): i32;
    fn clust_std_net_accept_v1(id: u64, dest: u64): i32;
    fn clust_std_net_addr_v1(id: u64, peer: i32, var out: Array<u8>): i32;
    fn clust_std_net_read_v1(id: u64, var data: Array<u8>): i64;
    fn clust_std_net_write_v1(id: u64, data: Array<u8>, offset: usize, count: usize): i64;
    fn clust_std_net_sendto_v1(id: u64, data: Array<u8>, family: i32, host: Array<u8>, port: i32): i64;
    fn clust_std_net_tls_v1(id: u64, server: i32, name: Array<u8>, path: Array<u8>): i32;
}

pub class Address {
    pub family: i32
    pub host: String
    pub port: usize

    new(family: i32, host: String, port: usize) {
        self.family = family;
        self.host = host;
        self.port = port;
    }
}

fn unpack(data: Array<u8>, count: i32): Result<Address, i32> {
    if count < 0 { return Result.Err(count); }
    if count < 3 { return Result.Err(-1); }
    let port = (data.at(1) as usize) * 256 + (data.at(2) as usize);
    return match decode_range(data, 3, count as usize) {
        Result.Ok(host) => Result.Ok(Address.new(data.at(0) as i32, host, port)),
        Result.Err(e) => Result.Err(e),
    };
}

pub fn ip(host: String, port: usize): Result<Address, i32> {
    if port > 65535 { return Result.Err(-1); }
    let text = terminated(host);
    var out = core.io.buffer(128);
    unsafe* {
        let n = clust_std_net_ip_v1(text, out);
        if n < 0 { return Result.Err(n); }
        return match decode_range(out, 3, n as usize) {
            Result.Ok(name) => Result.Ok(Address.new(out.at(0) as i32, name, port)),
            Result.Err(e) => Result.Err(e),
        };
    }
}

pub fn unix(path: String): Address { return Address.new(UNIX, path, 0); }

// One absolute limit covers every retry, including DNS and address fallback.
[Copy] struct Limit {
    end: Instant
    enabled: bool

    new(ms: u64) {
        let now = unwrap_or(instant(), Instant.new(0));
        let span = unwrap_or(core.time.from_millis(ms), Duration.new(18446744073709551615));
        self.end = unwrap_or(now.checked_add(span), Instant.new(18446744073709551615));
        self.enabled = ms != 0;
    }

    pub expired(self): bool {
        if !self.enabled { return false; }
        return unwrap_or(instant(), self.end).reached(self.end);
    }
}

class Lookup {
    pub id: u64
    new(name: Array<u8>) { unsafe* { self.id = clust_std_dns_start_v1(name); } }
    drop() { unsafe* { clust_std_dns_drop_v1(self.id); } }
}

fn lookup(host: String, port: usize, limit: Limit): async Result<Array<Address>, i32> {
    if host.len() == 0 || host.len() > 254 || port > 65535 { return Result.Err(-1); }
    var addresses: Array<Address> = [];
    match ip(host, port) {
        Result.Ok(value) => { addresses.push(value); },
        Result.Err(_) => {},
    };
    if addresses.len() != 0 { return Result.Ok(addresses); }
    let name = terminated(host);
    if name.len() == 0 { return Result.Err(-1); }
    let job = Lookup.new(name);
    var data = core.io.buffer(128);
    while true {
        if limit.expired() { return Result.Err(TIMED_OUT); }
        var n: i32 = 0;
        unsafe* { n = clust_std_dns_next_v1(job.id, addresses.len(), data); }
        if n == 0 {
            if addresses.len() == 0 { return Result.Err(LOOKUP_FAILED); }
            break;
        }
        if n == AGAIN { sleep_millis(1); }
        else {
            if n < 0 { return Result.Err(n); }
            match decode_range(data, 3, n as usize) {
                Result.Ok(text) => { addresses.push(Address.new(data.at(0) as i32, text, port)); },
                Result.Err(e) => { return Result.Err(e); },
            };
        }
    }
    return Result.Ok(addresses);
}

pub fn resolve(host: String, port: usize, timeout_ms: u64): async Result<Array<Address>, i32> {
    let limit = Limit.new(timeout_ms);
    return lookup(host, port, limit);
}

class Handle {
    pub id: u64
    new(id: u64) { self.id = id; }

    pub clone(self): Handle {
        self.control(1);
        return Handle.new(self.id);
    }

    pub control(self, op: i32): i32 {
        unsafe* { return clust_std_net_ctl_v1(self.id, op); }
    }

    pub open(self, kind: i32, address: Address): i32 {
        if address.port > 65535 { return -1; }
        let name = terminated(address.host);
        unsafe* {
            return clust_std_net_open_v1(self.id, kind, address.family, name, address.port as i32);
        }
    }

    pub address(self, peer: i32): Result<Address, i32> {
        var data = core.io.buffer(128);
        unsafe* {
            let n = clust_std_net_addr_v1(self.id, peer, data);
            return unpack(data, n);
        }
    }

    pub read(self, var data: Array<u8>, limit: Limit): async Result<usize, i32> {
        while true {
            if limit.expired() { return Result.Err(TIMED_OUT); }
            var n: i64 = 0;
            unsafe* { n = clust_std_net_read_v1(self.id, data); }
            if n >= 0 { return Result.Ok(n as usize); }
            if n != (AGAIN as i64) { return Result.Err(n as i32); }
            sleep_millis(1);
        }
        return Result.Err(-8);
    }

    drop() { self.control(0); }
}

fn allocate(): Handle {
    unsafe* {
        let id = clust_std_net_new_v1();
        assert(id != 0);
        return Handle.new(id);
    }
}

// The lease also runs on cancellation while the writer is asleep.
class WriteLease {
    socket: Handle
    new(socket: Handle) { self.socket = socket; }
    drop() { self.socket.control(7); }
}

pub class Stream {
    socket: Handle
    limit: Limit

    new(socket: Handle, limit: Limit) { self.socket = socket; self.limit = limit; }

    pub local_addr(self): Result<Address, i32> { return self.socket.address(0); }
    pub peer_addr(self): Result<Address, i32> { return self.socket.address(1); }
    pub set_timeout(var self, ms: u64) { self.limit = Limit.new(ms); }
    pub close(var self) { self.socket.control(2); }

    pub read(var self, var data: Array<u8>): async Result<usize, i32> {
        return self.socket.read(data, self.limit);
    }

    pub read_exact(var self, count: usize): async Result<Array<u8>, i32> {
        var out: Array<u8> = [];
        while out.len() < count {
            let remaining = count - out.len();
            var data = core.io.buffer(if remaining > 8192 { 8192 } else { remaining });
            match self.read(data) {
                Result.Ok(n) => {
                    if n == 0 { return Result.Err(UNEXPECTED_EOF); }
                    core.bytes.append_range(out, data, 0, n);
                },
                Result.Err(e) => { return Result.Err(e); },
            };
        }
        return Result.Ok(out);
    }

    pub write_range(var self, data: Array<u8>, start: usize, count: usize): async Result<usize, i32> {
        let rc = self.socket.control(6);
        if rc != 0 { return Result.Err(rc); }
        let lease = WriteLease.new(self.socket.clone());
        while true {
            if self.limit.expired() { return Result.Err(TIMED_OUT); }
            var n: i64 = 0;
            unsafe* { n = clust_std_net_write_v1(self.socket.id, data, start, count); }
            if n >= 0 { return Result.Ok(n as usize); }
            if n != (AGAIN as i64) { return Result.Err(n as i32); }
            sleep_millis(1);
        }
        return Result.Err(-8);
    }

    pub write(var self, data: Array<u8>): async Result<usize, i32> {
        return self.write_range(data, 0, data.len());
    }

    pub write_all(var self, data: Array<u8>): async Result<(), i32> {
        var cursor: usize = 0;
        while cursor < data.len() {
            match self.write_range(data, cursor, data.len() - cursor) {
                Result.Ok(n) => {
                    if n == 0 { return Result.Err(-10); }
                    cursor += n;
                },
                Result.Err(e) => { return Result.Err(e); },
            };
        }
        return Result.Ok(());
    }

    wait(var self, op: i32): async Result<(), i32> {
        while true {
            if self.limit.expired() { self.close(); return Result.Err(TIMED_OUT); }
            let rc = self.socket.control(op);
            if rc == 0 { return Result.Ok(()); }
            if rc != AGAIN { self.close(); return Result.Err(rc); }
            sleep_millis(1);
        }
        return Result.Err(-8);
    }

    pub shutdown_write(var self): async Result<(), i32> { return self.wait(4); }

    pub start_tls(var self, server: bool, name: String, path: String): async Result<(), i32> {
        let first = terminated(name);
        let second = terminated(path);
        unsafe* {
            let rc = clust_std_net_tls_v1(self.socket.id, if server { 1 } else { 0 }, first, second);
            if rc != 0 { self.close(); return Result.Err(rc); }
        }
        return self.wait(5);
    }
}

fn connect_until(address: Address, limit: Limit): async Result<Stream, i32> {
    if limit.expired() { return Result.Err(TIMED_OUT); }
    let socket = allocate();
    var rc = socket.open(2, address);
    while rc == AGAIN {
        if limit.expired() { return Result.Err(TIMED_OUT); }
        sleep_millis(1);
        rc = socket.control(3);
    }
    if rc != 0 { return Result.Err(rc); }
    return Result.Ok(Stream.new(socket, limit));
}

pub fn dial(address: Address, timeout_ms: u64): async Result<Stream, i32> {
    let limit = Limit.new(timeout_ms);
    return connect_until(address, limit);
}

fn connected(stream: Stream): Result<Stream, i32> { return Result.Ok(stream); }

pub fn dial_host(host: String, port: usize, timeout_ms: u64): async Result<Stream, i32> {
    let limit = Limit.new(timeout_ms);
    let list = match lookup(host, port, limit) {
        Result.Ok(items) => items,
        Result.Err(code) => { return Result.Err(code); },
    };
    var i: usize = 0;
    var status = LOOKUP_FAILED;
    while i < list.len() {
        match connect_until(list.at(i), limit) {
            Result.Ok(stream) => { return connected(stream); },
            Result.Err(e) => { status = e; },
        };
        i += 1;
    }
    return Result.Err(status);
}

pub class Listener {
    socket: Handle

    new(socket: Handle) { self.socket = socket; }

    pub local_addr(self): Result<Address, i32> { return self.socket.address(0); }
    pub close(self) { self.socket.control(2); }

    pub accept(self, timeout_ms: u64): async Result<Stream, i32> {
        let limit = Limit.new(timeout_ms);
        let stream = allocate();
        while true {
            if limit.expired() { return Result.Err(TIMED_OUT); }
            var rc: i32 = 0;
            unsafe* { rc = clust_std_net_accept_v1(self.socket.id, stream.id); }
            if rc == 0 { break; }
            if rc != AGAIN { return Result.Err(rc); }
            sleep_millis(1);
        }
        return Result.Ok(Stream.new(stream, Limit.new(0)));
    }
}

pub fn listen_at(address: Address): Result<Listener, i32> {
    let socket = allocate();
    let rc = socket.open(1, address);
    if rc != 0 { return Result.Err(rc); }
    return Result.Ok(Listener.new(socket));
}

pub class Datagram {
    socket: Handle

    new(socket: Handle) { self.socket = socket; }

    pub local_addr(self): Result<Address, i32> { return self.socket.address(0); }
    pub close(var self) { self.socket.control(2); }

    pub send_to(self, data: Array<u8>, dest: Address, timeout_ms: u64): async Result<usize, i32> {
        if dest.port > 65535 { return Result.Err(-1); }
        let name = terminated(dest.host);
        let limit = Limit.new(timeout_ms);
        while true {
            if limit.expired() { return Result.Err(TIMED_OUT); }
            var n: i64 = 0;
            unsafe* {
                n = clust_std_net_sendto_v1(self.socket.id, data, dest.family, name, dest.port as i32);
            }
            if n >= 0 { return Result.Ok(n as usize); }
            if n != (AGAIN as i64) { return Result.Err(n as i32); }
            sleep_millis(1);
        }
        return Result.Err(-8);
    }

    pub receive_from(self, var data: Array<u8>, timeout_ms: u64): async Result<(usize, Address), i32> {
        let limit = Limit.new(timeout_ms);
        let count = match self.socket.read(data, limit) {
            Result.Ok(n) => n,
            Result.Err(e) => { return Result.Err(e); },
        };
        return match self.socket.address(1) {
            Result.Ok(sender) => Result.Ok((count, sender)),
            Result.Err(e) => Result.Err(e),
        };
    }
}

pub fn bind_datagram(address: Address): Result<Datagram, i32> {
    let socket = allocate();
    let rc = socket.open(3, address);
    if rc != 0 { return Result.Err(rc); }
    return Result.Ok(Datagram.new(socket));
}
