use core.string.String;
use core.result.{Result, is_err, is_ok, unwrap_or};
use core.io.{BufferedReader, BufferedWriter, open_reader, create_writer};
use core.testing.{assert_bytes, assert_text};

fn encoding() {
    let source = String.new("café 🌍");
    let bytes = core.utf8.encode(source);
    match core.utf8.decode(bytes) {
        Result.Ok(value) => { assert_text(value, source); },
        Result.Err(_) => { assert(false); },
    };
    let invalid: Array<u8> = [192, 128];
    let surrogate: Array<u8> = [237, 160, 128];
    let high: Array<u8> = [244, 144, 128, 128];
    assert(is_err(core.utf8.decode(invalid)));
    assert(is_err(core.utf8.decode(surrogate)));
    assert(is_err(core.utf8.decode(high)));
    assert(is_err(core.utf8.decode_range(bytes, 4, 5)));
    assert(is_err(core.utf8.decode_range(bytes, 0, 4)));
    assert(is_err(core.utf8.decode_range(bytes, 1, 0)));
    var bad = String.new("data");
    bad.push(unicode_scalar_or_replacement(0));
    bad.append("suffix");
    assert(is_err(core.fs.create_dir(bad)));
    assert(is_err(open_reader(bad)));
    assert(is_err(core.env.get(bad)));
    let args: Array<String> = [bad];
    assert(is_err(core.process.run(String.new("echo"), args)));
}

fn paths() {
    assert_text(core.path.normalize(String.new("/a/..//../b/./")), String.new("/b"));
    assert_text(core.path.normalize(String.new("../a/../../c")), String.new("../../c"));
    assert_text(core.path.normalize(String.new("")), String.new("."));
    assert_text(core.path.join(String.new("a"), String.new("/b")), String.new("/b"));
    assert_text(core.path.parent(String.new("/file")), String.new("/"));
    assert_text(core.path.parent(String.new("one")), String.new("."));
    assert_text(core.path.extension(String.new("/a.b/.env")), String.new(""));
    assert_text(core.path.extension(String.new("/a.b/name.c.d")), String.new("d"));
    assert_text(core.path.file_name(String.new("a/🌍/")), String.new("🌍"));
}

fn streams(path: String) {
    var output = BufferedWriter.new(match create_writer(path) {
        Result.Ok(item) => item,
        Result.Err(_) => { assert(false); return; },
    }, 3);
    assert(is_ok(output.write_text(String.new("one\n\nlast"))));
    assert(output.pending() == 3);
    assert(is_ok(output.flush()) && output.pending() == 0);
    assert(is_ok(output.close()));
    assert(is_err(output.write_text(String.new("closed"))));
    var input = BufferedReader.new(match open_reader(path) {
        Result.Ok(item) => item,
        Result.Err(_) => { assert(false); return; },
    }, 2);
    var first: Array<u8> = [0];
    assert(unwrap_or(input.read(first), 0) == 1 && first.at(0) == 111);
    var line: Array<u8> = [];
    assert(unwrap_or(input.read_line(line), 0) == 3);
    assert(unwrap_or(input.read_line(line), 0) == 1);
    assert(unwrap_or(input.read_line(line), 0) == 4);
    assert(unwrap_or(input.read_line(line), 1) == 0);
    assert_bytes(line, core.utf8.encode(String.new("ne\n\nlast")));
    assert(is_ok(input.close()));
    assert(is_err(input.read_line(line)));
    var borrowed = core.io.stdout();
    assert(is_err(borrowed.write_range(first, 1, 1)));
    assert(is_ok(borrowed.close()));
    assert(is_err(borrowed.write(first)));
    assert(is_ok(core.io.stdout().write_text(String.new("ok\n"))));
}

fn files() {
    let dir = String.new("data");
    let path = core.path.join(dir, String.new("🌍.bin"));
    assert(!unwrap_or(core.fs.exists(path), true));
    assert(is_ok(core.fs.create_dir(dir)));
    match core.fs.create_dir(dir) {
        Result.Ok(_) => { assert(false); },
        Result.Err(err) => { assert(err == core.io.EXISTS); },
    };
    match core.fs.metadata(dir) {
        Result.Ok(meta) => { assert(meta.is_dir() && !meta.is_file()); },
        Result.Err(_) => { assert(false); },
    };
    let bytes: Array<u8> = [0, 255, 10];
    assert(is_ok(core.fs.write_file(path, bytes)));
    assert(is_ok(core.fs.append_file(path, bytes)));
    assert(is_err(core.fs.read_text(path)));
    assert(is_err(core.fs.remove_dir(dir)));
    assert(is_err(core.fs.read_dir(path)));
    match core.fs.read_file(path) {
        Result.Ok(data) => {
            let expected: Array<u8> = [0, 255, 10, 0, 255, 10];
            assert_bytes(data, expected);
        },
        Result.Err(_) => { assert(false); },
    };
    match core.fs.metadata(path) {
        Result.Ok(meta) => { assert(meta.size == 6 && meta.is_file()); },
        Result.Err(_) => { assert(false); },
    };
    match core.fs.read_dir(dir) {
        Result.Ok(names) => {
            assert(names.len() == 1);
            assert_text(names.at(0), core.path.file_name(path));
        },
        Result.Err(_) => { assert(false); },
    };
    streams(path);
    assert(is_ok(core.fs.write_text(path, String.new(""))));
    match core.fs.read_text(path) {
        Result.Ok(text) => { assert(text.is_empty()); },
        Result.Err(_) => { assert(false); },
    };
    assert(is_ok(core.fs.remove_file(path)));
    assert(is_ok(core.fs.remove_dir(dir)));
    match open_reader(path) {
        Result.Ok(_) => { assert(false); },
        Result.Err(err) => { assert(err == core.io.MISSING); },
    };
}

fn main(): i32 {
    encoding();
    paths();
    files();
    return 0;
}
