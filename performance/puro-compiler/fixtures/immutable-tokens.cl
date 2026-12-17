// Control: immutable str payloads do not test owning String cleanup.
enum TokenKind {
    Word(string),
    Integer(string),
    Float(string),
    StringLiteral(string),
    Character(char),
    Symbol(string),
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
    let word: string = "hello" + " world";
    tokens.push(Token.new(TokenKind.Word(word), 4, 0, 11));
    tokens.push(Token.new(TokenKind.Eof, 4, 11, 11));
    assert(tokens.len() == 2);
    assert(tokens[0].start == 0);
    assert(tokens[0].end == 11);
    assert(tokens[1].source == 4);
    return 0;
}
