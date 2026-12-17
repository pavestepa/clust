// Rust Vec<String> requires movable owned text and individual element cleanup.
use core.string.{String};

fn main(): i32 {
    var words: Array<String> = [];
    var word = String.new("hello");
    word.append(" world");
    words.push(word);
    assert(words.len() == 1);
    assert(words[0].len() == 11);
    return 0;
}
