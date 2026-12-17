// Control: string aliases the static str primitive on the pinned compiler.
fn main(): i32 {
    var words: Array<string> = [];
    let word: string = "hello" + " world";
    words.push(word);
    assert(words.len() == 1);
    assert(words[0].len() == 11);
    return 0;
}
