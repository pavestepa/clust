use crate::{
    builtins,
    symbols::{ident, Index},
};
use serde_json::{json, Value};

pub const LEGEND: &[&str] = &[
    "type",
    "class",
    "struct",
    "interface",
    "enum",
    "function",
    "method",
    "property",
    "variable",
    "parameter",
    "keyword",
    "decorator",
    "typeParameter",
];
pub fn tokens(index: &Index, u: &str) -> Value {
    let d = &index.docs[u];
    let mut data = Vec::new();
    let (mut line, mut col) = (0, 0);
    for (i, w) in d.words.iter().enumerate() {
        let word = d.word(i);
        if !ident(word) {
            continue;
        }
        let prev = d.word(i.wrapping_sub(1));
        let mut decl = 0;
        let kind = if builtins::KEYWORDS.split_whitespace().any(|k| k == word) {
            10
        } else if builtins::TYPES.split_whitespace().any(|k| k == word) {
            0
        } else if matches!(prev, "[" | ",") && builtins::DERIVES.iter().any(|v| v.0 == word) {
            11
        } else if let Some(s) = index.resolve(u, i) {
            decl = u32::from(s.uri == u && s.i == i);
            let before = index.docs[&s.uri].word(s.i.wrapping_sub(1));
            match s.kind {
                7 => match before {
                    "class" => 1,
                    "struct" => 2,
                    "interface" => 3,
                    "enum" => 4,
                    _ => 0,
                },
                3 => 5,
                2 => 6,
                5 => 7,
                6 if !matches!(before, "var" | "let") => 9,
                _ => 8,
            }
        } else if prev == "." && d.word(i + 1) == "(" {
            6
        } else {
            continue;
        };
        let pos = d.pos(w.start);
        let l = pos["line"].as_u64().unwrap() as u32;
        let c = pos["character"].as_u64().unwrap() as u32;
        data.extend([
            l - line,
            if l == line { c - col } else { c },
            word.len() as u32,
            kind,
            decl,
        ]);
        (line, col) = (l, c);
    }
    json!({"data":data})
}
