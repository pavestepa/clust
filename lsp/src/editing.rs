use crate::document::Document;
use serde_json::{json, Value};

// Expose only brace transitions and whitespace before a line's first token.
pub fn lines(d: &Document) -> Value {
    let mut rows = vec![];
    let mut previous = 0;
    for (i, w) in d.words.iter().enumerate() {
        let delta = match d.word(i) {
            "{" => 1,
            "}" => -1,
            _ => 0,
        };
        let start = d.text[previous..w.start]
            .rfind(['\r', '\n'])
            .map(|j| previous + j + 1)
            .or((i == 0).then_some(0));
        previous = w.end;
        if let Some(start) = start {
            let prefix = &d.text[start..w.start];
            if prefix.bytes().all(|b| matches!(b, b' ' | b'\t')) {
                rows.push(json!({"range":d.range(start,w.start),"prefix":prefix,"delta":delta}));
                continue;
            }
        }
        if delta != 0 {
            rows.push(json!({"delta":delta}));
        }
    }
    Value::Array(rows)
}
pub fn fixes(d: &Document, params: &Value) -> Value {
    let mut out = vec![];
    if let Some(errors) = params["context"]["diagnostics"].as_array() {
        for error in errors {
            let message = error["message"].as_str().unwrap_or("");
            if message.contains("';'") || message.contains("semicolon") {
                let Some(offset) = d.offset(&error["range"]["start"]) else {
                    continue;
                };
                let i = d.words.partition_point(|w| w.end <= offset);
                if i == 0 || d.word(i - 1) == ";" {
                    continue;
                }
                let at = d.words[i - 1].end;
                out.push(json!({"diagnostic":error,"range":d.range(at,at)}));
            }
        }
    }
    json!(out)
}

pub fn imports(index: &crate::symbols::Index, uri: &str, params: &Value) -> Vec<Value> {
    let mut actions = vec![];
    let Some(errors) = params["context"]["diagnostics"].as_array() else {
        return actions;
    };
    for e in errors {
        let msg = e["message"].as_str().unwrap_or("");
        if !msg.starts_with("unknown ") {
            continue;
        }
        let Some(name) = msg.split('\'').nth(1) else {
            continue;
        };
        for s in &index.symbols {
            if s.uri == uri || !s.public || s.name != name || !s.owner.is_empty() || s.kind == 6 {
                continue;
            }
            let Some(module) = index.modules.get(&s.uri) else {
                continue;
            };
            let mut parts = vec!["crate".to_owned()];
            parts.extend(module.iter().cloned());
            parts.push(name.into());
            let import = parts.join(".");
            actions.push(json!({"diagnostic":e,"range":index.docs[uri].range(0,0),"path":import}));
        }
    }
    actions
}
