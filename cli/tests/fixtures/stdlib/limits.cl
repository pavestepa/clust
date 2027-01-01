use core.string.String;
use core.result.{Result, is_err, is_ok};
use core.io.{Reader, BufferedWriter, open_reader, stdout};

fn exhaust(path: String) {
    var held: Array<Reader> = [];
    while held.len() < 128 {
        match open_reader(path) {
            Result.Ok(item) => { held.push(item); },
            Result.Err(err) => {
                assert(err == core.io.EXHAUSTED);
                assert(held.len() > 0);
                return;
            },
        };
    }
    assert(false);
}

fn main(): i32 {
    let path = String.new("main.cl");
    exhaust(path);
    var i: usize = 0;
    while i < 128 {
        // A failed consumer must still release each input descriptor.
        let input = match open_reader(path) {
            Result.Ok(reader) => reader,
            Result.Err(_) => { return 1; },
        };
        assert(is_err(core.io.copy(input, stdout())));
        i += 1;
    }
    var sink = BufferedWriter.new(stdout(), 16);
    assert(is_ok(sink.write_text(String.new("pending"))));
    assert(is_err(sink.flush()) && sink.pending() == 7);
    assert(is_err(sink.close()) && sink.pending() == 7);
    exhaust(path);
    assert(is_ok(open_reader(path)));
    return 0;
}
