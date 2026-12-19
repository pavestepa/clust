use crate::{
    builtins,
    symbols::{ident, Index},
};
use serde_json::{json, Value};

pub fn tokens(index: &Index, u: &str) -> Value {
    let d = &index.docs[u];
    let mut data = Vec::new();

    for (i, w) in d.words.iter().enumerate() {
        let word = d.word(i);
        if !ident(word) {
            continue;
        }
        let prev = d.word(i.wrapping_sub(1));
        let mut decl = 0;
        let constructor = word == "new"
            && !matches!(prev, "." | "fn")
            && d.word(i + 1) == "("
            && index
                .resolve(u, i)
                .is_some_and(|s| s.uri == u && s.i == i && s.kind == 2);
        let kind = if constructor || matches!(word, "pub" | "static" | "async" | "extern") {
            "modifier"
        } else if prev == "mod"
            || word == "crate"
            || (d.word(i + 1) == "." && index.module_at(u, i).is_some())
        {
            "module"
        } else if builtins::KEYWORDS.split_whitespace().any(|k| k == word) {
            // Preserve the grammar's separate control, declaration, literal
            // and receiver colors instead of overriding them with one token.
            continue;
        } else if builtins::TYPES.split_whitespace().any(|k| k == word) {
            "type"
        } else if matches!(prev, "[" | ",") && builtins::DERIVES.iter().any(|v| v.0 == word) {
            "derive"
        } else if let Some(s) = index.resolve(u, i) {
            decl = u32::from(s.uri == u && s.i == i);
            let before = index.docs[&s.uri].word(s.i.wrapping_sub(1));
            match s.kind {
                7 => match before {
                    "class" => "class",
                    "struct" => "struct",
                    "interface" => "interface",
                    "enum" => "enum",
                    _ => "type",
                },
                3 => "function",
                2 => "method",
                5 => "field",
                6 if !matches!(before, "var" | "let") => "parameter",
                _ => "local",
            }
        } else if prev == "." && d.word(i + 1) == "(" {
            "method"
        } else {
            continue;
        };
        let pos = d.pos(w.start);
        data.push(json!([
            pos["line"],
            pos["character"],
            word.len(),
            kind,
            decl
        ]));
    }
    Value::Array(data)
}
