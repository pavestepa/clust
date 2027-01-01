use core.string.String;
use core.result.Result;
use core.io.{Reader, copy, stdin, stdout, open_reader};

fn fail(code: i32): i32 {
    var text = String.new("cat: ");
    text.append(core.io.message(code));
    core.log.error(text);
    return 1;
}

fn send(input: Reader): i32 {
    return match copy(input, stdout()) {
        Result.Ok(_) => 0,
        Result.Err(err) => fail(err),
    };
}

fn main(): i32 {
    let args = match core.env.args() {
        Result.Ok(items) => items,
        Result.Err(err) => { return fail(err); },
    };
    if args.len() < 2 { return send(stdin()); }
    var i: usize = 1;
    while i < args.len() {
        if args.at(i).equals(String.new("-")) {
            if send(stdin()) != 0 { return 1; }
        } else {
            match open_reader(args.at(i)) {
                Result.Ok(input) => { if send(input) != 0 { return 1; } },
                Result.Err(err) => { return fail(err); },
            };
        }
        i += 1;
    }
    return 0;
}
