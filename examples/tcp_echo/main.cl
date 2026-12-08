use core.time.{sleep};
use core.net.{listen, connect, TcpSocket};
use core.result.Result;

fn echo(listener: TcpSocket): async i32 {
    let stream = match listener.accept() {
        Result.Ok(value) => value,
        Result.Err(_) => { return 2; },
    };
    let bytes = match stream.receive_exact(2) {
        Result.Ok(value) => value,
        Result.Err(_) => { return 3; },
    };
    return match stream.send_all(bytes, 2) {
        Result.Ok(_) => 0,
        Result.Err(_) => 5,
    };
}

fn main(): async i32 {
    let listener = match listen({127, 0, 0, 1}, 0) {
        Result.Ok(value) => value,
        Result.Err(_) => { return 1; },
    };
    let port = listener.local_port();
    let task = spawn(echo(listener));
    let connection = match connect({127, 0, 0, 1}, port) {
        Result.Ok(value) => value,
        Result.Err(_) => { return 6; },
    };
    let initial = match connection.receive(0) {
        Result.Ok(value) => value,
        Result.Err(_) => { return 7; },
    };
    assert(initial.0 == 0);
    assert(match connection.send_all(initial.1, 1) { Result.Ok(_) => true, Result.Err(_) => false });
    sleep(5);
    assert(match connection.send_all(initial.1, 1) { Result.Ok(_) => true, Result.Err(_) => false });
    assert(match connection.receive_exact(2) { Result.Ok(value) => value[0] == 0 && value[1] == 0, Result.Err(_) => false });
    return task.join();
}
