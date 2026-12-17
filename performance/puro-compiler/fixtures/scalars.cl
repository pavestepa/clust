use core.char.from_u32;
use core.option.Option;
use core.string.String;

fn check_scalar(value: u32, valid: bool) {
    match from_u32(value) {
        Option.Some(c) => { assert(valid); assert((c as u32) == value); },
        Option.None => { assert(!valid); },
    };
}

fn main(): i32 {
    check_scalar(0, true);
    check_scalar(55295, true);
    check_scalar(55296, false);
    check_scalar(57343, false);
    check_scalar(57344, true);
    check_scalar(65533, true);
    check_scalar(1114111, true);
    check_scalar(1114112, false);
    check_scalar(4294967295, false);
    var text = String.new("");
    match from_u32(128512) {
        Option.Some(c) => { text.push(c); },
        Option.None => { assert(false); },
    };
    assert(text.len() == 4);
    assert(text.at(0) == 240);
    assert(text.at(1) == 159);
    assert(text.at(2) == 152);
    assert(text.at(3) == 128);
    return 0;
}
