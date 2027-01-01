use core.string.String;
use core.result.{Result, is_err, unwrap_or};
use core.testing.assert_text;

fn main(): i32 {
    let args = match core.env.args() {
        Result.Ok(items) => items,
        Result.Err(err) => { return if err == core.utf8.INVALID_UTF8 { 9 } else { 1 }; },
    };
    assert(args.len() == 5 && !args.at(0).is_empty());
    assert_text(args.at(1), String.new(""));
    assert_text(args.at(2), String.new("café 🌍"));
    assert_text(args.at(3), String.new("--release"));
    assert_text(args.at(4), String.new("two words"));
    match core.env.get(String.new("CLUST_TEST_EMPTY")) {
        Result.Ok(text) => { assert(text.is_empty()); },
        Result.Err(_) => { assert(false); },
    };
    match core.env.get(String.new("CLUST_TEST_VALUE")) {
        Result.Ok(text) => { assert_text(text, args.at(2)); },
        Result.Err(_) => { assert(false); },
    };
    match core.env.get(String.new("CLUST_TEST_ABSENT")) {
        Result.Ok(_) => { assert(false); },
        Result.Err(err) => { assert(err == core.io.MISSING); },
    };
    assert(is_err(core.env.get(String.new("bad=name"))));
    match core.env.current_dir() {
        Result.Ok(path) => { assert(core.path.is_absolute(path)); },
        Result.Err(_) => { assert(false); },
    };
    let nothing: Array<String> = [];
    assert(is_err(core.process.run(String.new(""), nothing)));
    assert(is_err(core.process.run(String.new("./missing-child"), nothing)));
    let print_args: Array<String> = [
        String.new("<%s>\n"), String.new(""), String.new("café 🌍"), String.new("$PATH * a b")
    ];
    assert(unwrap_or(core.process.run(String.new("printf"), print_args), 1) == 0);
    let status: Array<String> = [String.new("-c"), String.new("exit 7")];
    return unwrap_or(core.process.run(String.new("/bin/sh"), status), 1);
}
