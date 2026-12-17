// Rust TokenKind owns non-static word, numeric and decoded string payloads.
use core.string.{String};
enum TokenKind {
    Word(String),
    Integer(String),
    Float(String),
    StringLiteral(String),
    Character(char),
    Symbol(str),
    Newline,
    Eof,
}

class Token {
    pub kind: TokenKind;
    pub source: usize;
    pub start: usize;
    pub end: usize;
    new(kind: TokenKind, source: usize, start: usize, end: usize) {
        self.kind = kind;
        self.source = source;
        self.start = start;
        self.end = end;
    }
}

fn main(): i32 {
    var tokens: Array<Token> = [];
    var word = String.new("hello");
    word.append(" world");
    tokens.push(Token.new(TokenKind.Word(word), 4, 0, 11));
    tokens.push(Token.new(TokenKind.Eof, 4, 11, 11));
    assert(tokens.len() == 2);
    assert(tokens[0].start == 0);
    assert(tokens[0].end == 11);
    assert(tokens[1].source == 4);
    let length: usize = match tokens[0].kind {
        TokenKind.Word(value) => value.len(),
        _ => 0,
    };
    assert(length == 11);
    return 0;
}
