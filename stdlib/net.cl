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
