mod expression;
mod item;
mod iteration;
mod pattern;
mod types;

use crate::{
    ast::*,
    lexer::{lex, Token, TokenKind},
    source::{Diagnostic, SourceId, Span},
};

type Result<T> = std::result::Result<T, Diagnostic>;

pub struct Parsed {
    pub module: Option<Module>,
    pub diagnostics: Vec<Diagnostic>,
}

pub use parse as parse_clust;

/// Diagnostic code for retired syntax that application sources may no longer use.
pub const DEPRECATED_SYNTAX: &str = "E0109";

/// Message for retired view syntax (`ref` patterns and prefix `*`).
const NO_VIEWS: &str =
    "`ref` and `*` are not part of Clust: use the value directly, a `var` parameter, or shared state";

#[derive(Clone, Copy, PartialEq, Eq)]
enum Mode {
    /// Accepts retired forms such as `-> T` results; used by compiler tests.
    Lenient,
    /// Internal grammar for compiler-selected bundled modules and backend fixtures.
    Internal,
    /// Application grammar used by the CLI and the language server.
    Application,
}

/// Parse a Clust source file, still accepting retired syntax.
pub fn parse(source: SourceId, text: &str) -> Parsed {
    parse_mode(source, text, Mode::Lenient)
}

/// Parse an application source file. Retired forms (`-> T` results,
/// `fn(...)` closures, `core.weak` imports, `ref` patterns and prefix `*`)
/// are rejected with
/// [`DEPRECATED_SYNTAX`].
pub fn parse_application(source: SourceId, text: &str) -> Parsed {
    parse_mode(source, text, Mode::Application)
}

/// Internal grammar for compiler-selected bundled modules and backend fixtures.
pub(crate) fn parse_internal(source: SourceId, text: &str) -> Parsed {
    parse_mode(source, text, Mode::Internal)
}

fn parse_mode(source: SourceId, text: &str, mode: Mode) -> Parsed {
    let lexed = lex(source, text);
    if !lexed.diagnostics.is_empty() {
        return Parsed {
            module: None,
            diagnostics: lexed.diagnostics,
        };
    }
    let last = lexed.tokens[0].span;
    let mut parser = Parser {
        tokens: lexed.tokens,
        pos: 0,
        depth: 0,
        last,
        edits: Vec::new(),
        constructor: false,
        cells: Vec::new(),
        internal: mode == Mode::Internal,
        strict: mode == Mode::Application,
    };
    match parser.module() {
        Ok(module) => Parsed {
            module: Some(module),
            diagnostics: Vec::new(),
        },
        Err(error) => Parsed {
            module: None,
            diagnostics: vec![error],
        },
    }
}

struct Parser {
    cells: Vec<shared::Cell>,
    internal: bool,
    /// Rejects retired syntax in application sources.
    strict: bool,
    constructor: bool,
    tokens: Vec<Token>,
    pos: usize,
    depth: usize,
    last: Span,
    edits: Vec<(usize, Token)>,
}

impl Parser {
    fn module(&mut self) -> Result<Module> {
        let mut items = Vec::new();
        self.separators();
        while !self.at_eof() {
            items.push(self.item()?);
            self.separators();
        }
        Ok(Module { items })
    }
}

mod boundaries;
mod cursor;
mod statements;
mod shared;
