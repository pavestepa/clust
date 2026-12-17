use core.string.String;
use crate.diagnostic.Diagnostic;
use crate.lexer.{Token, TokenKind};
use crate.source.Span;

// Only the current token can have an unconsumed suffix. Keeping the original
// token immutable makes even a nested rollback a single position restore.
[Copy] pub struct Mark {
    pub pos: usize;
    pub offset: usize;
    pub last: Span;
    new(pos: usize, offset: usize, last: Span) {
        self.pos = pos;
        self.offset = offset;
        self.last = last;
    }
}

fn same(value: str, expected: str): bool {
    if value.len() != expected.len() { return false; }
    var i: usize = 0;
    while i < value.len() {
        if value[i] != expected[i] { return false; }
        i += 1;
    }
    return true;
}

pub class Cell {
    pub name: String;
    pub slot: String;
    pub published: bool;
    pub fields: Array<String>;
    new(name: String, slot: String, published: bool, fields: Array<String>) {
        self.fields = fields;
        self.name = name;
        self.slot = slot;
        self.published = published;
    }
}

pub class Cursor {
    pub cells: Array<Cell>;
    pub cell_base: usize;
    pub tokens: Array<Token>;
    pub pos: usize;
    pub offset: usize;
    pub last: Span;
    pub depth: usize;
    pub trusted: bool;
    pub in_constructor: bool;
    new(tokens: Array<Token>) {
        self.last = Span.new(tokens[0].span.source, tokens[0].span.start, tokens[0].span.end);
        self.tokens = tokens;
        let cells: Array<Cell> = [];
        self.cells = cells;
        self.cell_base = 0;
        self.pos = 0;
        self.offset = 0;
        self.depth = 0;
        self.trusted = false;
        self.in_constructor = false;
    }
    pub fn mark(self): Mark { return Mark.new(self.pos, self.offset, Span.new(self.last.source, self.last.start, self.last.end)); }
    pub fn restore(var self, mark: Mark) {
        self.pos = mark.pos;
        self.offset = mark.offset;
        self.last = Span.new(mark.last.source, mark.last.start, mark.last.end);
    }
    pub fn span(self): Span {
        let span = self.tokens[self.pos].span;
        return Span.new(span.source, span.start + self.offset, span.end);
    }
    pub fn at(self, expected: str): bool { return token_at(self.tokens[self.pos], self.offset, expected); }
    pub fn word(self, expected: str): bool { return token_word(self.tokens[self.pos], expected); }
    pub fn eof(self): bool {
        let result: bool = match self.tokens[self.pos].kind { TokenKind.Eof => true, _ => false, };
        return result;
    }
    pub fn newline(self): bool {
        let result: bool = match self.tokens[self.pos].kind { TokenKind.Newline => true, _ => false, };
        return result;
    }
    pub fn bump(var self) {
        self.last = self.span();
        if !self.eof() { self.pos += 1; self.offset = 0; }
    }
    pub fn eat(var self, expected: str): bool {
        if !self.at(expected) { return false; }
        self.bump();
        return true;
    }
    pub fn eat_word(var self, expected: str): bool {
        if !self.word(expected) { return false; }
        self.bump();
        return true;
    }
    pub fn lines(var self) { while self.newline() { self.bump(); } }
    pub fn separators(var self) { while self.newline() || self.at(";") { self.bump(); } }
    pub fn close_angle(var self): bool {
        if self.eat(">") { return true; }
        if !self.at(">>") && !self.at(">=") && !self.at(">>=") { return false; }
        let here = self.span();
        self.last = Span.new(here.source, here.start, here.start + 1);
        self.offset += 1;
        return true;
    }
    pub fn error(self, message: str): Diagnostic {
        return Diagnostic.new("E0200", String.new(message), self.span());
    }
    pub fn nesting_error(self): Diagnostic {
        return Diagnostic.new("E0201", String.new("syntax nesting limit exceeded"), self.span());
    }
    pub fn enter(var self): bool {
        if self.depth >= 32 { return false; }
        self.depth += 1;
        return true;
    }
    pub fn leave(var self) { self.depth -= 1; }
}

pub fn token_at(token: Token, offset: usize, expected: str): bool {
    let result: bool = match token.kind {
        TokenKind.Symbol(value) => symbol_matches(offset, value, expected),
        _ => false,
    };
    return result;
}
fn symbol_matches(offset: usize, value: str, expected: str): bool {
    if offset == 0 { return same(value, expected); }
    if offset == 1 && same(value, ">>=") { return same(expected, ">="); }
    if same(value, ">>") { return same(expected, ">"); }
    return same(expected, "=");
}
pub fn token_word(token: Token, expected: str): bool {
    let result: bool = match token.kind {
        TokenKind.Word(value) => {
            if value.len() != expected.len() { return false; }
            var i: usize = 0;
            while i < value.len() {
                if value.byte_at(i) != expected[i] { return false; }
                i += 1;
            }
            true
        },
        _ => false,
    };
    return result;
}
