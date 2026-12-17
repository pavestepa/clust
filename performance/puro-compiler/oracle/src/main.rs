//! Test-only adapter for the frozen Rust frontend.
mod project;
mod polymorphism {
    pub fn site(span: super::Span, offset: usize) -> super::Span {
        span.synthetic(offset)
    }
}
mod tree;
use clust_frontend::{ast, lexer, source};
include!(concat!(env!("OUT_DIR"), "/internal/adapter.rs"));
use clust_frontend::{
    lexer::{lex, TokenKind},
    source::{Diagnostic, Source, SourceId, Span},
};
use std::io::{self, Read, Write};

fn number(out: &mut Vec<u8>, value: usize) {
    out.extend_from_slice(&(value as u64).to_le_bytes());
}
fn blob(out: &mut Vec<u8>, value: &[u8]) {
    number(out, value.len());
    out.extend_from_slice(value);
}
fn span(out: &mut Vec<u8>, value: Span) {
    number(out, value.source.0);
    number(out, value.start);
    number(out, value.end);
}
fn record(out: &mut Vec<u8>, tag: u8, value: &[u8]) {
    out.push(tag);
    blob(out, value);
}
fn take_number(input: &mut &[u8]) -> Option<usize> {
    let (bytes, rest) = input.split_at_checked(8)?;
    *input = rest;
    usize::try_from(u64::from_le_bytes(bytes.try_into().ok()?)).ok()
}
fn take_blob<'a>(input: &mut &'a [u8]) -> Option<&'a str> {
    let length = take_number(input)?;
    let (bytes, rest) = input.split_at_checked(length)?;
    *input = rest;
    std::str::from_utf8(bytes).ok()
}
fn diagnostic(out: &mut Vec<u8>, d: &Diagnostic, sources: &[Source]) {
    let mut payload = Vec::new();
    span(&mut payload, d.span);
    blob(&mut payload, d.code.as_bytes());
    blob(&mut payload, d.message.as_bytes());
    number(&mut payload, d.notes.len());
    for note in &d.notes {
        span(&mut payload, note.span);
        blob(&mut payload, note.message.as_bytes());
    }
    blob(&mut payload, d.render(sources).as_bytes());
    record(out, 3, &payload);
}

fn segments(out: &mut Vec<u8>, path: &[String]) {
    for s in path {
        let mut data = vec![];
        blob(&mut data, s.as_bytes());
        record(out, 8, &data);
    }
}

fn modules(out: &mut Vec<u8>, module: &clust_frontend::ast::Module) {
    use clust_frontend::ast::{Attribute, ItemKind};
    for item in &module.items {
        let (name, body, bindings) = match &item.kind {
            ItemKind::Module { name, body } => (name.as_str(), body.as_ref(), &[][..]),
            ItemKind::Extern(_) => ("", None, &[][..]),
            ItemKind::Function(f) if f.c_abi => ("", None, &[][..]),
            ItemKind::Function(f) => (f.name.as_str(), None, &[][..]),
            ItemKind::Use(bindings) => ("", None, bindings.as_slice()),
            ItemKind::Aggregate { name, .. }
            | ItemKind::Interface { name, .. }
            | ItemKind::Const { name, .. }
            | ItemKind::Enum { name, .. } => (name.as_str(), None, &[][..]),
        };
        tree::attributes(out, &item.attributes);
        let scope = item
            .attributes
            .iter()
            .find_map(|attr| {
                if let Attribute::Visibility(parts) = attr {
                    Some(parts.as_slice())
                } else {
                    None
                }
            })
            .unwrap_or(&[]);
        let mut payload = vec![];
        span(&mut payload, item.span);
        payload.push(item.private as u8);
        payload.push(body.is_some() as u8);
        number(&mut payload, body.map_or(0, |m| m.items.len()));
        number(&mut payload, scope.len());
        number(&mut payload, bindings.len());
        blob(&mut payload, name.as_bytes());
        record(out, 6, &payload);
        segments(out, scope);
        for b in bindings {
            let mut data = vec![b.glob as u8];
            number(&mut data, b.path.len());
            blob(&mut data, b.alias.as_deref().unwrap_or("").as_bytes());
            record(out, 7, &data);
            segments(out, &b.path);
        }
        if let ItemKind::Enum {
            generics, variants, ..
        } = &item.kind
        {
            tree::enumeration(out, generics, variants);
        }
        if let ItemKind::Const { ty, value, .. } = &item.kind {
            tree::constant(out, ty, value);
        }
        if matches!(
            item.kind,
            ItemKind::Aggregate { .. } | ItemKind::Interface { .. }
        ) {
            tree::aggregate(out, item);
        }
        if let ItemKind::Function(f) = &item.kind {
            if f.c_abi {
                tree::foreign(out, 16, std::slice::from_ref(f));
            } else {
                tree::function(out, f);
            }
        }
        if let ItemKind::Extern(functions) = &item.kind {
            tree::foreign(out, 17, functions);
        }
        if let Some(child) = body {
            modules(out, child);
        }
    }
}

// Only visibility() is called. Supply the private names used by its sibling helpers.
use ast::{Attribute, Item};
use clust_frontend::ast as a;
type Result<T, E = Diagnostic> = std::result::Result<T, E>;
fn error(span: Span, code: &'static str, message: impl Into<String>) -> Diagnostic {
    Diagnostic::new(code, message, span)
}
use std::collections::BTreeMap;
type Symbols = BTreeMap<String, Symbol>;
#[derive(Clone, PartialEq)]
enum Origin {
    Declaration,
    Ambiguous,
}
#[derive(Clone)]
#[allow(dead_code)]
struct Symbol {
    canonical: String,
    module: Option<Vec<String>>,
    restriction: Option<Vec<String>>,
    origin: Origin,
}

fn scopes(out: &mut Vec<u8>, module: &ast::Module, path: &mut Vec<String>, sources: &[Source]) {
    for item in &module.items {
        match visibility::visibility(item, path) {
            Ok(scope) => {
                let mut data = vec![scope.is_some() as u8];
                let parts = scope.unwrap_or_default();
                number(&mut data, parts.len());
                record(out, 18, &data);
                segments(out, &parts);
            }
            Err(error) => diagnostic(out, &error, sources),
        }
        if let ast::ItemKind::Module {
            name,
            body: Some(child),
        } = &item.kind
        {
            path.push(name.clone());
            scopes(out, child, path, sources);
            path.pop();
        }
    }
}

fn evaluate(input: &[u8], source_only: bool) -> Option<Vec<u8>> {
    if !source_only {
        if let Some(data) = input.strip_prefix(b"PJ01") {
            return project::project(data, 0);
        }
        #[cfg(matched)]
        if let Some(data) = input.strip_prefix(b"PF02") {
            return project::project(data, 20);
        }
        #[cfg(matched)]
        if let Some(data) = input.strip_prefix(b"PX02") {
            return project::project(data, 19);
        }
        #[cfg(matched)]
        if let Some(data) = input.strip_prefix(b"PW02") {
            return project::project(data, 17);
        }
        #[cfg(matched)]
        if let Some(data) = input.strip_prefix(b"PS02") {
            return project::project(data, 15);
        }
        #[cfg(matched)]
        if let Some(data) = input.strip_prefix(b"PO02") {
            return project::project(data, 14);
        }
        #[cfg(matched)]
        if let Some(data) = input.strip_prefix(b"PI02") {
            return project::project(data, 13);
        }
        #[cfg(matched)]
        if let Some(data) = input.strip_prefix(b"PV02") {
            return project::project(data, 12);
        }
        #[cfg(matched)]
        if let Some(data) = input.strip_prefix(b"PN02") {
            return project::project(data, 11);
        }
        #[cfg(matched)]
        if let Some(data) = input.strip_prefix(b"PM02") {
            return project::project(data, 10);
        }
        #[cfg(matched)]
        if let Some(data) = input.strip_prefix(b"PY01") {
            return project::project(data, 9);
        }
        #[cfg(matched)]
        if let Some(data) = input.strip_prefix(b"PG01") {
            return project::project(data, 8);
        }
        #[cfg(matched)]
        if let Some(data) = input.strip_prefix(b"PQ01") {
            return project::project(data, 7);
        }
        #[cfg(matched)]
        if let Some(data) = input.strip_prefix(b"PB01") {
            return project::project(data, 6);
        }
        #[cfg(matched)]
        if let Some(data) = input.strip_prefix(b"PD01") {
            return project::project(data, 5);
        }
        #[cfg(matched)]
        if let Some(data) = input.strip_prefix(b"PT01") {
            return project::project(data, 4);
        }
        #[cfg(matched)]
        if let Some(data) = input.strip_prefix(b"PH01") {
            return project::project(data, 3);
        }
        if let Some(data) = input.strip_prefix(b"PK01") {
            return project::project(data, 1);
        }
        if let Some(data) = input.strip_prefix(b"PL01") {
            return project::project(data, 2);
        }
    }
    let trusted = !source_only && input.starts_with(b"PI01");
    let scope_probe = !source_only && input.starts_with(b"PV01");
    let module_probe = !source_only && input.starts_with(b"PM01");
    let mut input = input.strip_prefix(if trusted {
        b"PI01"
    } else if scope_probe {
        b"PV01"
    } else if module_probe {
        b"PM01"
    } else if source_only {
        b"PS01"
    } else {
        b"PC01"
    })?;
    let id = take_number(&mut input)?;
    // Bound the source table in this test transport.
    if id > 1024 {
        return None;
    }
    let path = take_blob(&mut input)?;
    let text = take_blob(&mut input)?;
    if !input.is_empty() {
        return None;
    }
    let source = Source::new(path, text);
    let mut sources = vec![Source::new("", ""); id];
    sources.push(source);
    let source = &sources[id];
    let mut out = b"PR01".to_vec();

    if source_only {
        let mut payload = Vec::new();
        number(&mut payload, id);
        blob(&mut payload, source.name.as_bytes());
        number(&mut payload, source.text.len());
        // The private line-start index is observable through location().
        let starts: Vec<_> = (0..=text.len())
            .filter(|&offset| {
                source
                    .location(offset)
                    .is_some_and(|(_, column)| column == 1)
            })
            .collect();
        number(&mut payload, starts.len());
        for start in starts {
            number(&mut payload, start);
        }
        record(&mut out, 4, &payload);
    }

    for offset in 0..=text.len() + usize::from(source_only) {
        let mut payload = Vec::new();
        number(&mut payload, offset);
        match source.location(offset) {
            Some((line, column)) => {
                payload.push(1);
                number(&mut payload, line);
                number(&mut payload, column);
            }
            None => payload.push(0),
        }
        record(&mut out, 1, &payload);
    }

    if scope_probe || module_probe || trusted {
        let parsed = if trusted {
            let value = internal::parse_internal(SourceId(id), text);
            clust_frontend::parser::Parsed {
                module: value.module,
                diagnostics: value.diagnostics,
            }
        } else {
            clust_frontend::parser::parse_application(SourceId(id), text)
        };
        if let Some(module) = parsed.module {
            if scope_probe {
                scopes(&mut out, &module, &mut vec![], &sources);
            } else {
                modules(&mut out, &module);
            }
        }
        for d in parsed.diagnostics {
            diagnostic(&mut out, &d, &sources);
        }
        record(&mut out, 255, &[]);
        return Some(out);
    }
    if source_only {
        let make = |source, start, end| Span {
            source: SourceId(source),
            start,
            end,
        };
        for (base, role) in [
            (make(id, 1, text.len() + 1), 2),
            (make(id, usize::MAX, usize::MAX), usize::MAX),
            (make(id, text.len(), text.len()), 65535),
        ] {
            let generated = base.synthetic(role);
            let mut payload = Vec::new();
            for value in [
                base,
                generated,
                generated.source_origin(),
                generated.synthetic(7),
                base.join(make(id, 0, usize::MAX)),
            ] {
                span(&mut payload, value);
            }
            record(&mut out, 5, &payload);
        }
        let primary = Diagnostic::new("E0001", "source probe 🌍", make(id, 1, 2).synthetic(3))
            .with_note(make(id, text.len(), text.len()), "end")
            .with_note(make(id, text.len() + 1, text.len() + 1), "past end")
            .with_note(make(id + 1, 17, 18), "missing")
            .with_note(make(0, 0, 0), "first");
        diagnostic(&mut out, &primary, &sources);
        diagnostic(
            &mut out,
            &Diagnostic::new("E0002", "missing primary", make(id + 1, 3, 5)),
            &sources,
        );
        record(&mut out, 255, &[]);
        return Some(out);
    }

    let lexed = lex(SourceId(id), text);
    for token in lexed.tokens {
        let mut payload = Vec::new();
        span(&mut payload, token.span);
        let (tag, text) = match &token.kind {
            TokenKind::Word(s) => (1, s.as_bytes()),
            TokenKind::Integer(s) => (2, s.as_bytes()),
            TokenKind::Float(s) => (3, s.as_bytes()),
            TokenKind::String(s) => (4, s.as_bytes()),
            TokenKind::Symbol(s) => (6, s.as_bytes()),
            TokenKind::Newline => (7, &[][..]),
            TokenKind::Eof => (8, &[][..]),
            TokenKind::Char(c) => {
                payload.push(5);
                blob(&mut payload, &(*c as u32).to_le_bytes());
                record(&mut out, 2, &payload);
                continue;
            }
        };
        payload.push(tag);
        blob(&mut payload, text);
        record(&mut out, 2, &payload);
    }
    for d in &lexed.diagnostics {
        diagnostic(&mut out, d, &sources);
    }
    record(&mut out, 255, &[]);
    Some(out)
}

fn main() -> io::Result<()> {
    let command = std::env::args().nth(1);
    let prepare = cfg!(matched) && command.as_deref() == Some("--prepare");
    let bodies = cfg!(matched) && command.as_deref() == Some("--hir");
    let mir = cfg!(matched) && command.as_deref() == Some("--mir");
    let origins = cfg!(matched) && command.as_deref() == Some("--origins");
    let writes = cfg!(matched) && command.as_deref() == Some("--writes");
    if prepare || bodies || mir || origins || writes || command.as_deref() == Some("--resolve") {
        let path = std::env::args().nth(2).expect("missing source");
        let loaded = clust_frontend::modules::load_application(std::path::Path::new(&path), "app");
        if loaded.module.is_none() {
            for error in loaded.diagnostics {
                eprintln!("{}", error.render(&loaded.sources));
            }
            std::process::exit(1);
        }
        #[cfg(matched)]
        if mir || origins || writes {
            let phase = if writes {
                20
            } else if origins {
                16
            } else {
                11
            };
            match puro_project_oracle::check::flow(loaded.module.as_ref().unwrap(), phase) {
                Ok(data) => {
                    let mut rest = data.as_slice();
                    let (mut functions, mut blocks) = (0, 0);
                    let (mut borrowed, mut storage) = (0, 0);
                    while !rest.is_empty() {
                        let tag = rest[0];
                        functions += usize::from(rest[0] == 40);
                        blocks += usize::from(rest[0] == 43);
                        rest = &rest[1..];
                        let len = take_number(&mut rest).unwrap();
                        let mut item = &rest[..len];
                        if tag == 47 && item[0] != 0 {
                            borrowed += 1;
                        }
                        if tag == 49 || tag == 50 {
                            storage += 1;
                        }
                        if tag == 48 || tag == 51 {
                            let _function = take_number(&mut item).unwrap();
                            let message = take_blob(&mut item).unwrap();
                            let location = |data: &mut &[u8]| Span {
                                source: SourceId(take_number(data).unwrap()),
                                start: take_number(data).unwrap(),
                                end: take_number(data).unwrap(),
                            };
                            let (code, note) = if tag == 51 {
                                ("E0396", "this owner cannot outlive the caller's storage")
                            } else {
                                (
                                    "E0395",
                                    "this owner ends its lifetime when the function exits",
                                )
                            };
                            let mut d = Diagnostic::new(code, message, location(&mut item));
                            if !item.is_empty() {
                                d = d.with_note(location(&mut item), note);
                            }
                            eprintln!("{}", d.render(&loaded.sources));
                            std::process::exit(1);
                        }
                        rest = &rest[len..];
                    }
                    if writes {
                        println!("provisional storage writes for {functions} functions, {storage} write dependencies");
                    } else if origins {
                        println!("provisional result origins for {functions} functions, {borrowed} borrowed results, {storage} storage dependencies");
                    } else {
                        println!("unverified MIR for {functions} functions and {blocks} blocks");
                    }
                }
                Err(errors) => {
                    for error in errors {
                        eprintln!("{}", error.render(&loaded.sources));
                    }
                    std::process::exit(1);
                }
            }
            return Ok(());
        }
        #[cfg(matched)]
        if bodies {
            match puro_project_oracle::check::bodies(loaded.module.as_ref().unwrap()) {
                Ok(functions) => println!(
                    "provisional HIR for {} functions (ownership and MIR verification pending)",
                    functions.len()
                ),
                Err(errors) => {
                    for error in errors {
                        eprintln!("{}", error.render(&loaded.sources));
                    }
                    std::process::exit(1);
                }
            }
            return Ok(());
        }
        #[cfg(matched)]
        if prepare {
            if let Err(error) =
                puro_project_oracle::check::prepare_declarations(loaded.module.as_ref().unwrap())
            {
                eprintln!("{}", error.render(&loaded.sources));
                std::process::exit(1);
            }
            println!("experimental syntax preparation completed (not a type or ownership check)");
            return Ok(());
        }
        println!("module resolution passed (not a type or ownership check)");
        return Ok(());
    }
    let mut bytes = Vec::new();
    io::stdin().read_to_end(&mut bytes)?;
    let source_only = std::env::args().nth(1).as_deref() == Some("--source");
    match evaluate(&bytes, source_only) {
        Some(out) => io::stdout().write_all(&out),
        None => {
            eprintln!("invalid PC01 input");
            std::process::exit(2);
        }
    }
}
