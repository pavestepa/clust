// Secondary experiment. Reuse the port's lexer to ignore strings and comments.
mod alphabet;
mod lexer;
mod source;
mod diagnostic;
mod cursor;
use crate.cursor.Cursor;
use crate.lexer.Lexed;
extern "C" fn getchar(): i32;

fn has_array(): bool {
    var bytes: Array<u8> = [];
    while true {
        var next: i32 = 0;
        unsafe* { next = getchar(); }
        if next < 0 { break; }
        bytes.push(next as u8);
    }
    var lexed = Lexed.new(1);
    lexed.run(bytes);
    if lexed.diagnostics.len() != 0 { return false; }
    var cursor = Cursor.new(lexed.tokens);
    while !cursor.eof() {
        if cursor.eat_word("Array") {
            cursor.lines();
            if cursor.at("<") { return true; }
        } else {
            cursor.bump();
        }
    }
    return false;
}
