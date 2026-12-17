use core.option.Option;

// Unicode scalar values exclude UTF-16 surrogate code points.
pub fn from_u32(value: u32): Option<char> {
    if value > 1114111 || (value >= 55296 && value <= 57343) {
        return Option.None;
    }
    return Option.Some(unicode_scalar_or_replacement(value));
}
