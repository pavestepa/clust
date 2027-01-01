use core.string.String;
use core.result.Result;
use core.io.{Reader, BufferedReader, BufferedWriter};

fn fail(code: i32): i32 {
    var text = String.new("grep: ");
    text.append(core.io.message(code));
    core.log.error(text);
    return 2;
}

// Literal byte search within a line. The final LF is a separator.
fn contains(line: Array<u8>, pattern: String): bool {
    var end = line.len();
    if end > 0 && line.at(end - 1) == 10 { end -= 1; }
    var i: usize = 0;
    while pattern.len() <= end - i {
        var j: usize = 0;
        while j < pattern.len() && line.at(i + j) == pattern.at(j) { j += 1; }
        if j == pattern.len() { return true; }
        i += 1;
    }
    return false;
}

fn search(source: Reader, pattern: String): i32 {
    var input = BufferedReader.new(source, 4096);
    var sink = BufferedWriter.new(core.io.stdout(), 4096);
    var line: Array<u8> = [];
    var status = 1;
    while true {
        line.clear();
        let size = match input.read_line(line) {
            Result.Ok(count) => count,
            Result.Err(err) => { return fail(err); },
        };
        if size == 0 { break; }
        if contains(line, pattern) {
            match sink.write_all(line) {
                Result.Ok(_) => { status = 0; },
                Result.Err(err) => { return fail(err); },
            };
        }
    }
    return match sink.close() {
        Result.Ok(_) => status,
        Result.Err(err) => fail(err),
    };
}

fn main(): i32 {
    let args = match core.env.args() {
        Result.Ok(items) => items,
        Result.Err(err) => { return fail(err); },
    };
    if args.len() < 2 || args.len() > 3 {
        core.log.error(String.new("usage: grep pattern [file]"));
        return 2;
    }
    if args.len() == 2 || args.at(2).equals(String.new("-")) {
        return search(core.io.stdin(), args.at(1));
    }
    return match core.io.open_reader(args.at(2)) {
        Result.Ok(input) => search(input, args.at(1)),
        Result.Err(err) => fail(err),
    };
}
