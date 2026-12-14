use clust_frontend::{lexer::lex, parser::parse_application, source::SourceId};
use serde_json::{json, Value};

pub fn completions() -> Value {
    let mut items: Vec<_> = crate::builtins::KEYWORDS
        .split_whitespace()
        .map(|word| json!({"label":word,"kind":14}))
        .collect();
    items.extend(
        crate::builtins::TYPES
            .split_whitespace()
            .map(|word| json!({"label":word,"kind":7})),
    );
    items.extend(
        crate::builtins::DERIVES
            .iter()
            .map(|(name, doc)| json!({"label":name,"kind":8,"detail":doc})),
    );
    Value::Array(items)
}

fn position(text: &str, offset: usize) -> Value {
    let mut line = 0;
    let mut character = 0;
    let mut previous_cr = false;
    for c in text[..offset].chars() {
        match c {
            '\r' => {
                line += 1;
                character = 0;
            }
            '\n' => {
                line += usize::from(!previous_cr);
                character = 0;
            }
            _ => character += c.len_utf16(),
        }
        previous_cr = c == '\r';
    }
    json!({"line":line,"character":character})
}

pub fn diagnostics(text: &str) -> Vec<Value> {
    let id = SourceId(0);
    let lexed = lex(id, text);
    let errors = if !lexed.diagnostics.is_empty() {
        lexed.diagnostics
    } else {
        let parsed = parse_application(id, text);
        let mut errors = parsed.diagnostics;
        if let Some(span) = parsed
            .module
            .as_ref()
            .and_then(|module| module.application_rust_import())
        {
            errors.push(clust_frontend::source::Diagnostic::new(
                "E0505",
                "application Rust imports are retired; use extern C and FFI",
                span,
            ));
        }
        errors
    };
    errors.into_iter().map(|error| json!({
        "severity":1,"source":"clust","code":error.code,"message":error.message,
        "range":{"start":position(text,error.span.start),"end":position(text,error.span.end)}
    })).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn editor_diagnostics_reject_retired_syntax() {
        for text in [
            "fn main() -> i32 { return 0; }",
            "fn main(): i32 { let f = fn(): i32 { return 0; }; return f(); }",
            "use core.weak.{Weak};\nfn main(): i32 { return 0; }",
            "fn main(): i32 { let x = 1; let ref y = x; return y; }",
            "fn main(): i32 { var x = 1; *x = 2; return x; }",
        ] {
            let errors = diagnostics(text);
            assert_eq!(errors.len(), 1, "{text}: {errors:?}");
            assert_eq!(errors[0]["code"], "E0109", "{text}: {errors:?}");
        }
        assert!(diagnostics("fn main(): i32 { return 0; }").is_empty());
    }
}
