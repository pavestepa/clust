use core.string.String;

fn append_code(var destination: String, scalar: u32) {
    destination.push(scalar as char);
}

fn main(): i32 {
    var text = String.new("");
    append_code(text, 128512);
    assert(text.len() == 4);
    assert(text.at(0) == 240);
    assert(text.at(1) == 159);
    assert(text.at(2) == 152);
    assert(text.at(3) == 128);
    return 0;
}
