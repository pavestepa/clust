use core.string.String;
use core.result.Result;
use core.net.{Stream, dial_host};

// An empty trust path selects the provider's default trust store.
pub fn client(var stream: Stream, host: String, trust: String): async Result<(), i32> {
    return stream.start_tls(false, host, trust);
}

pub fn server(var stream: Stream, chain: String, key: String): async Result<(), i32> {
    return stream.start_tls(true, chain, key);
}

pub fn connect(host: String, port: usize, trust: String, timeout_ms: u64): async Result<Stream, i32> {
    let connection = match dial_host(host, port, timeout_ms) {
        Result.Ok(value) => value,
        Result.Err(code) => { return Result.Err(code); },
    };
    var connection;
    return match client(connection, host, trust) {
        Result.Ok(_) => Result.Ok(connection),
        Result.Err(code) => Result.Err(code),
    };
}
