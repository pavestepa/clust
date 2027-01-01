use core.io.{BufferedWriter, WOULD_BLOCK, buffer, stdout, stdin, stderr};
use core.result.{Result, is_ok, unwrap_or};
use core.string.String;

// The parent keeps a nonblocking socket full until this application has
// observed the pending suffix and announced that the reader can start.
fn main(): i32 {
    let size: usize = 4194304;
    var bytes = buffer(size);
    bytes.set(0, 1);
    bytes.set(size - 1, 2);
    var writer = BufferedWriter.new(stdout(), size);
    assert(is_ok(writer.write_all(bytes)));
    match writer.flush() {
        Result.Ok(_) => { return 1; },
        Result.Err(err) => { assert(err == WOULD_BLOCK); },
    };
    assert(writer.pending() > 0 && writer.pending() < size);
    assert(is_ok(stderr().write_text(String.new("ready\n"))));
    var signal = buffer(1);
    assert(unwrap_or(stdin().read(signal), 0) == 1);
    assert(is_ok(writer.flush()));
    assert(writer.pending() == 0);
    assert(is_ok(writer.close()));
    return 0;
}
