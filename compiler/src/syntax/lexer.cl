use core.string.String;
use core.char.from_u32;
use core.option.Option;
use crate.source.{Source, Span, decode};
use crate.diagnostic.{Diagnostic, append_scalar};
use crate.alphabet.alphabetic;

pub enum TokenKind {
    Word(String), Integer(String), Float(String), StringLiteral(String),
    Character(char), Symbol(str), Newline, Eof,
}

pub class Token {
    pub kind: TokenKind;
    pub span: Span;
    new(kind: TokenKind, span: Span) { self.kind = kind; self.span = span; }
}

fn digit(c: u32): u32 {
    if c >= 48 && c <= 57 { return c - 48; }
    if c >= 65 && c <= 70 { return c - 55; }
    if c >= 97 && c <= 102 { return c - 87; }
    return 16;
}

fn letter(c: u32): bool {
    return (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95;
}

fn peek(text: Array<u8>, i: usize): u32 {
    if i >= text.len() { return 4294967295; }
    return text[i] as u32;
}

fn word_end(text: Array<u8>, start: usize): usize {
    var i = start;
    while i < text.len() {
        let c = peek(text, i);
        if !letter(c) && digit(c) >= 10 { break; }
        i += 1;
    }
    return i;
}

fn decimal_end(text: Array<u8>, start: usize): usize {
    var i = start;
    while i < text.len() {
        let c = peek(text, i);
        if c != 95 && digit(c) >= 10 { break; }
        i += 1;
    }
    return i;
}

fn digits(text: Array<u8>, start: usize, end: usize, radix: u32): bool {
    var previous = false;
    var i = start;
    while i < end {
        let c = peek(text, i);
        if c == 95 {
            if !previous { return false; }
            previous = false;
        } else if digit(c) < radix { previous = true; }
        else { return false; }
        i += 1;
    }
    return previous;
}

fn spelling(text: Array<u8>, start: usize, end: usize): String {
    var value = String.new("");
    var i = start;
    while i < end {
        append_scalar(value, text[i] as u32);
        i += 1;
    }
    return value;
}

fn starts(text: Array<u8>, start: usize, symbol: str): bool {
    if symbol.len() > text.len() - start { return false; }
    var i: usize = 0;
    while i < symbol.len() {
        if text[start + i] != symbol[i] { return false; }
        i += 1;
    }
    return true;
}

fn symbol_at(text: Array<u8>, start: usize): str {
    if starts(text, start, "->") { return "->"; }
    if starts(text, start, "<<=") { return "<<="; }
    if starts(text, start, ">>=") { return ">>="; }
    if starts(text, start, "...") { return "..."; }
    if starts(text, start, "..=") { return "..="; }
    if starts(text, start, "=>") { return "=>"; }
    if starts(text, start, "==") { return "=="; }
    if starts(text, start, "!=") { return "!="; }
    if starts(text, start, "<=") { return "<="; }
    if starts(text, start, ">=") { return ">="; }
    if starts(text, start, "&&") { return "&&"; }
    if starts(text, start, "||") { return "||"; }
    if starts(text, start, "<<") { return "<<"; }
    if starts(text, start, ">>") { return ">>"; }
    if starts(text, start, "+=") { return "+="; }
    if starts(text, start, "-=") { return "-="; }
    if starts(text, start, "*=") { return "*="; }
    if starts(text, start, "/=") { return "/="; }
    if starts(text, start, "%=") { return "%="; }
    if starts(text, start, ".*") { return ".*"; }
    if starts(text, start, "&=") { return "&="; }
    if starts(text, start, "|=") { return "|="; }
    if starts(text, start, "^=") { return "^="; }
    if starts(text, start, "..") { return ".."; }
    if starts(text, start, "(") { return "("; }
    if starts(text, start, ")") { return ")"; }
    if starts(text, start, "{") { return "{"; }
    if starts(text, start, "}") { return "}"; }
    if starts(text, start, "[") { return "["; }
    if starts(text, start, "]") { return "]"; }
    if starts(text, start, ",") { return ","; }
    if starts(text, start, ";") { return ";"; }
    if starts(text, start, ":") { return ":"; }
    if starts(text, start, ".") { return "."; }
    if starts(text, start, "+") { return "+"; }
    if starts(text, start, "-") { return "-"; }
    if starts(text, start, "*") { return "*"; }
    if starts(text, start, "/") { return "/"; }
    if starts(text, start, "%") { return "%"; }
    if starts(text, start, "&") { return "&"; }
    if starts(text, start, "|") { return "|"; }
    if starts(text, start, "^") { return "^"; }
    if starts(text, start, "!") { return "!"; }
    if starts(text, start, "=") { return "="; }
    if starts(text, start, "<") { return "<"; }
    if starts(text, start, ">") { return ">"; }
    if starts(text, start, "#") { return "#"; }
    if starts(text, start, "?") { return "?"; }
    return "";
}

pub class Lexed {
    pub tokens: Array<Token>;
    pub diagnostics: Array<Diagnostic>;
    pub pos: usize;
    pub id: usize;
    new(id: usize) {
        let tokens: Array<Token> = [];
        let diagnostics: Array<Diagnostic> = [];
        self.tokens = tokens;
        self.diagnostics = diagnostics;
        self.pos = 0;
        self.id = id;
    }

    fn span(self, start: usize): Span { return Span.new(self.id, start, self.pos); }

    fn error(var self, start: usize, code: str, message: str) {
        let span = self.span(start);
        let value = String.new(message);
        self.diagnostics.push(Diagnostic.new(code, value, span));
    }

    fn newline(var self, text: Array<u8>) {
        let start = self.pos;
        self.pos += 1;
        if text[start] == 13 && peek(text, self.pos) == 10 { self.pos += 1; }
        let span = self.span(start);
        self.tokens.push(Token.new(TokenKind.Newline, span));
    }

    fn comment(var self, text: Array<u8>) {
        let start = self.pos;
        self.pos += 2;
        var depth: usize = 1;
        while self.pos < text.len() {
            if starts(text, self.pos, "/*") { depth += 1; self.pos += 2; }
            else if starts(text, self.pos, "*/") {
                self.pos += 2;
                depth -= 1;
                if depth == 0 { return; }
            } else if text[self.pos] == 10 || text[self.pos] == 13 { self.newline(text); }
            else { self.pos += decode(text, self.pos).width; }
        }
        self.error(start, "E0002", "unterminated block comment");
    }

    fn number(var self, text: Array<u8>) {
        let start = self.pos;
        var radix: u32 = 10;
        if starts(text, start, "0x") { radix = 16; }
        else if starts(text, start, "0o") { radix = 8; }
        else if starts(text, start, "0b") { radix = 2; }
        var floating = false;
        if radix != 10 {
            self.pos = word_end(text, start + 2);
            if !digits(text, start + 2, self.pos, radix) {
                self.error(start, "E0003", "invalid digits or separators in integer literal");
            }
        } else {
            self.pos = decimal_end(text, start);
            var valid = digits(text, start, self.pos, 10);
            if peek(text, self.pos) == 46 && digit(peek(text, self.pos + 1)) < 10 {
                floating = true;
                let fraction = self.pos + 1;
                self.pos = decimal_end(text, fraction);
                valid = valid && digits(text, fraction, self.pos, 10);
            }
            if peek(text, self.pos) == 101 || peek(text, self.pos) == 69 {
                floating = true;
                self.pos += 1;
                if peek(text, self.pos) == 43 || peek(text, self.pos) == 45 { self.pos += 1; }
                let exponent = self.pos;
                self.pos = decimal_end(text, exponent);
                valid = valid && digits(text, exponent, self.pos, 10);
            }
            if letter(peek(text, self.pos)) {
                let suffix = self.pos;
                self.pos = word_end(text, suffix);
                valid = valid && !floating && self.pos == suffix + 3 && starts(text, suffix, "u64");
            }
            if !valid { self.error(start, "E0003", "invalid numeric literal or unsupported suffix"); }
        }

        let span = self.span(start);
        if floating { self.tokens.push(Token.new(TokenKind.Float(spelling(text, start, self.pos)), span)); }
        else { self.tokens.push(Token.new(TokenKind.Integer(spelling(text, start, self.pos)), span)); }
    }

    // A sentinel above Unicode represents a malformed escape.
    fn escape(var self, text: Array<u8>): u32 {
        let c = peek(text, self.pos);
        if self.pos >= text.len() || c == 10 || c == 13 { return 1114112; }
        self.pos += decode(text, self.pos).width;
        if c == 92 || c == 34 || c == 39 { return c; }
        if c == 110 { return 10; }
        if c == 114 { return 13; }
        if c == 116 { return 9; }
        if c == 48 { return 0; }
        if c == 120 {
            let a = digit(peek(text, self.pos));
            if a == 16 { return 1114112; }
            self.pos += 1;
            let b = digit(peek(text, self.pos));
            if b == 16 { return 1114112; }
            self.pos += 1;
            if a >= 8 { return 1114112; }
            return a * 16 + b;
        }
        if c != 117 || peek(text, self.pos) != 123 { return 1114112; }
        self.pos += 1;
        let begin = self.pos;
        var value: u32 = 0;
        while digit(peek(text, self.pos)) < 16 {
            if self.pos - begin < 6 { value = value * 16 + digit(peek(text, self.pos)); }
            self.pos += 1;
        }
        if peek(text, self.pos) != 125 { return 1114112; }
        let count = self.pos - begin;
        self.pos += 1;
        if count == 0 || count > 6 { return 1114112; }
        return value;
    }

    fn quoted(var self, text: Array<u8>, quote: u32) {
        let start = self.pos;
        self.pos += 1;
        var closed = false;
        var value = String.new("");
        var count: usize = 0;
        var last: char = 'a';
        while self.pos < text.len() {
            let scalar = decode(text, self.pos);
            if scalar.code == quote {
                self.pos += 1;
                closed = true;
                break;
            }
            if scalar.code == 10 || scalar.code == 13 { break; }
            let at = self.pos;
            self.pos += scalar.width;
            var code = scalar.code;
            if code == 92 { code = self.escape(text); }
            match from_u32(code) {
                Option.Some(c) => { value.push(c); last = c; count += 1; },
                Option.None => { self.error(at, "E0004", "invalid escape sequence or Unicode scalar"); },
            };
        }
        if !closed { self.error(start, "E0005", "unterminated literal; raw newlines are forbidden"); }
        let span = self.span(start);
        if quote == 34 { self.tokens.push(Token.new(TokenKind.StringLiteral(value), span)); }
        else if count == 1 { self.tokens.push(Token.new(TokenKind.Character(last), span)); }
        else { self.error(start, "E0006", "char literal must contain exactly one Unicode scalar"); }
    }

    pub fn run(var self, text: Array<u8>) {
        if text.len() >= 3 && text[0] == 239 && text[1] == 187 && text[2] == 191 { self.pos = 3; }
        while self.pos < text.len() {
            let start = self.pos;
            let c = peek(text, start);
            if c == 32 || c == 9 || c == 12 { self.pos += 1; }
            else if c == 10 || c == 13 { self.newline(text); }
            else if starts(text, start, "//") {
                while self.pos < text.len() && text[self.pos] != 10 && text[self.pos] != 13 {
                    self.pos += 1;
                }
            } else if starts(text, start, "/*") { self.comment(text); }
            else if letter(c) {
                self.pos = word_end(text, start);

                let span = self.span(start);
                self.tokens.push(Token.new(TokenKind.Word(spelling(text, start, self.pos)), span));
            } else if digit(c) < 10 { self.number(text); }
            else if c == 34 || c == 39 { self.quoted(text, c); }
            else if c == 96 {
                self.pos += 1;
                while self.pos < text.len() && text[self.pos] != 96 { self.pos += 1; }
                if self.pos < text.len() { self.pos += 1; }
                self.error(start, "E0105", "interpolation is not supported in the current Clust lexer");
            } else {
                let symbol = symbol_at(text, start);
                if symbol.len() != 0 {
                    self.pos += symbol.len();
                    let span = self.span(start);
                    self.tokens.push(Token.new(TokenKind.Symbol(symbol), span));
                } else {
                    let scalar = decode(text, start);
                    self.pos += scalar.width;
                    let code: str = if alphabetic(scalar.code) { "E0110" } else { "E0001" };
                    self.error(start, code, "unexpected character; identifiers must use ASCII");
                }
            }
        }
        let end = self.span(self.pos);
        self.tokens.push(Token.new(TokenKind.Eof, end));
    }
}
