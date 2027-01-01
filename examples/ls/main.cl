use core.string.String;
use core.result.Result;
use core.io.BufferedWriter;

fn fail(code: i32): i32 {
    var text = String.new("ls: ");
    text.append(core.io.message(code));
    core.log.error(text);
    return 1;
}

fn main(): i32 {
    let args = match core.env.args() {
        Result.Ok(items) => items,
        Result.Err(err) => { return fail(err); },
    };
    if args.len() > 2 {
        core.log.error(String.new("usage: ls [directory]"));
        return 2;
    }
    let dir = if args.len() == 2 { args.at(1).clone() } else { String.new(".") };
    let names = match core.fs.read_dir(dir) {
        Result.Ok(items) => items,
        Result.Err(err) => { return fail(err); },
    };
    var sink = BufferedWriter.new(core.io.stdout(), 4096);
    var i: usize = 0;
    while i < names.len() {
        var line = names.at(i).clone();
        line.append("\n");
        match sink.write_text(line) {
            Result.Ok(_) => {},
            Result.Err(err) => { return fail(err); },
        };
        i += 1;
    }
    return match sink.close() {
        Result.Ok(_) => 0,
        Result.Err(err) => fail(err),
    };
}
