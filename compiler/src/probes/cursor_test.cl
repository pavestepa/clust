mod alphabet;
mod lexer;
mod source;
mod diagnostic;
mod cursor;
use crate.cursor.Cursor;
use crate.lexer.Lexed;

fn main(): i32 {
    let source = "A<B<C>>=x;\n>> >= >";
    var bytes: Array<u8> = [];
    var i: usize = 0;
    while i < source.len() { bytes.push(source[i]); i += 1; }
    var lexed = Lexed.new(7);
    lexed.run(bytes);
    assert(lexed.diagnostics.len() == 0);
    var c = Cursor.new(lexed.tokens);
    assert(c.eat_word("A"));
    let outer = c.mark();
    assert(c.eat("<"));
    assert(c.eat_word("B"));
    assert(c.eat("<"));
    assert(c.eat_word("C"));
    assert(c.close_angle());
    assert(c.last.start == 5 && c.last.end == 6);
    let inner = c.mark();
    assert(c.at(">="));
    assert(c.close_angle());
    assert(c.eat("="));
    assert(c.word("x"));
    c.restore(inner);
    assert(c.at(">=") && c.span().start == 6 && c.span().end == 8);
    c.restore(outer);
    assert(c.last.end == 1 && c.at("<"));
    while !c.at(">>=") && !c.eof() { c.bump(); }
    assert(c.eat(">>="));
    assert(c.eat_word("x"));
    c.separators();
    assert(c.close_angle());
    assert(c.close_angle());
    assert(c.close_angle());
    assert(c.eat("="));
    assert(c.close_angle());
    assert(!c.close_angle());
    assert(c.eof());
    c.bump();
    assert(c.eof());
    while c.depth < 31 { assert(c.enter()); }
    assert(c.enter());
    assert(!c.enter());
    let failure = c.nesting_error();
    assert(failure.notes.len() == 0 && failure.span.start == source.len());
    c.leave();
    assert(c.enter());
    return 0;
}
