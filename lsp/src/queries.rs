use crate::{
    analysis::{Analysis, Documents},
    editing, language,
    symbols::{ident, Index},
};
use serde_json::{json, Value};

pub fn inspect(
    method: &str,
    p: &Value,
    open: &Documents,
    a: &Analysis,
) -> Result<Value, &'static str> {
    let u = p["textDocument"]["uri"]
        .as_str()
        .ok_or("Missing document")?;
    let mut docs = a.files.clone();
    docs.extend(open.clone());
    let Some(d) = docs.get(u) else {
        return Ok(Value::Null);
    };
    let mut index = Index::new(
        &docs,
        a.groups.get(u),
        u,
        a.roots.get(u).map(|p| p.as_path()),
    );
    index.checked(a);
    match method {
        "tokens" => return Ok(crate::semantic::tokens(&index, u)),
        "hints" if !a.current(u, d) => return Ok(json!([])),
        "indent" => return Ok(editing::lines(d)),
        "fixes" => {
            let mut actions = editing::fixes(d, p);
            actions
                .as_array_mut()
                .unwrap()
                .extend(editing::imports(&index, u, p));
            return Ok(actions);
        }
        "hints" => {
            let from = d.offset(&p["range"]["start"]).unwrap_or(0);
            let to = d.offset(&p["range"]["end"]).unwrap_or(d.text.len());
            let mut hints = a.hints.get(u).cloned().unwrap_or_default();
            if a.errors.contains_key(u) {
                crate::call_hints::source(&index, u, &mut hints);
            }
            hints.retain(|h| {
                d.offset(&h["position"])
                    .is_some_and(|n| (from..=to).contains(&n))
            });
            hints.sort_by_key(|h| d.offset(&h["position"]));
            return Ok(json!(hints));
        }
        _ => {}
    }
    let pos = d.offset(&p["position"]).ok_or("Invalid position")?;
    let end = d.words.partition_point(|w| w.start < pos);
    let under = d.words.partition_point(|w| w.end <= pos);
    let i = if d
        .words
        .get(under)
        .is_some_and(|w| w.start <= pos && ident(d.word(under)))
    {
        under
    } else {
        end.saturating_sub(1)
    };

    if method == "location" {
        if let Some(target) = index.module_at(u, i) {
            return Ok(json!([target, docs[target].range(0, 0)]));
        }
    }
    if method == "candidates" {
        let dot = (end > 0 && d.word(end - 1) == ".")
            .then(|| end - 1)
            .or_else(|| (end >= 2 && d.word(end - 2) == ".").then(|| end - 2));
        let module = dot
            .and_then(|j| j.checked_sub(1))
            .and_then(|j| index.module_at(u, j));
        if let Some(target) = module {
            let exports = index
                .symbols
                .iter()
                .filter(|s| s.uri == target && s.public && s.kind != 6 && s.owner.is_empty())
                .map(|s| json!([s.name, s.kind, s.signature]))
                .collect();
            return Ok(Value::Array(exports));
        }
        let owner = dot
            .and_then(|j| j.checked_sub(1))
            .map(|j| index.receiver(u, j));
        if let Some(receiver) = dot.and_then(|j| j.checked_sub(1)) {
            let fields = index.callback_fields(u, receiver);
            if !fields.is_empty() {
                return Ok(json!(fields
                    .into_iter()
                    .map(|(name, ty)| json!([name, 5, ty]))
                    .collect::<Vec<_>>()));
            }
        }
        let mut result = if owner.is_some() {
            vec![]
        } else {
            language::completions().as_array().unwrap().clone()
        };
        let lineage = owner
            .as_deref()
            .map(|t| index.lineage(t))
            .unwrap_or_default();
        if let Some(ty) = &owner {
            result.extend(
                crate::builtins::members(ty)
                    .iter()
                    .map(|s| crate::builtins::completion(s)),
            );
        }
        for s in &index.symbols {
            let label = if owner.is_none() && s.uri != u {
                let Some(alias) = index.visible_name(u, s) else {
                    continue;
                };
                alias
            } else {
                &s.name
            };
            let visible = match &owner {
                Some(_) => {
                    lineage.contains(&s.owner)
                        && (s.public || dot.is_some_and(|j| j > 0 && d.word(j - 1) == "self"))
                }
                None => {
                    s.owner.is_empty()
                        && (s.public || s.uri == u)
                        && (s.kind != 6
                            || (s.uri == u
                                && s.i < i
                                && i < s.limit
                                && d.words.get(i).is_some_and(|w| {
                                    super::symbols::Index::ancestor(d, w.scope, s.scope)
                                })))
                }
            };
            if visible {
                if owner.is_some() && result.iter().any(|entry| entry[0] == s.name) {
                    continue;
                }
                let detail = owner.as_ref().map_or_else(
                    || s.signature.clone(),
                    |ty| index.specialize(ty, &s.owner, &s.signature),
                );
                result.push(json!([label, s.kind, detail]));
            }
        }
        return Ok(json!(result));
    }
    let builtin = |i: usize| {
        if i < 2 || d.word(i - 1) != "." {
            return None;
        }
        crate::builtins::members(&index.receiver(u, i - 2))
            .into_iter()
            .find(|v| v.split('(').next() == Some(d.word(i)))
    };
    if method == "symbol" {
        if let Some(sig) = builtin(i) {
            return Ok(json!({"signature":sig,"range":d.token_range(i)}));
        }
    }
    if method == "signature" {
        let mut depth = 0;
        let mut active = 0;
        for j in (0..end).rev() {
            match d.word(j) {
                ")" | "]" | "}" => depth += 1,
                "(" | "[" | "{" if depth > 0 => depth -= 1,
                "," if depth == 0 => active += 1,
                "(" if depth == 0 && j > 0 => {
                    if let Some(sig) = builtin(j - 1) {
                        let args = sig.split_once('(').unwrap().1.rsplit_once(')').unwrap().0;
                        let params = args
                            .split(", ")
                            .filter(|v| !v.is_empty())
                            .collect::<Vec<_>>();
                        return Ok(json!({"signature":sig,"params":params,"active":active}));
                    }
                    if let Some(s) = index.resolve(u, j - 1) {
                        let ty = if j >= 3 && d.word(j - 2) == "." {
                            index.receiver(u, j - 3)
                        } else {
                            String::new()
                        };
                        let signature = index.specialize(&ty, &s.owner, &s.signature);
                        return Ok(
                            json!({"signature":signature,"params":s.params.iter().map(|p|index.specialize(&ty,&s.owner,p)).collect::<Vec<_>>(),"active":active}),
                        );
                    }
                    break;
                }
                _ => {}
            }
        }
        return Ok(Value::Null);
    }
    let Some(s) = index.resolve(u, i) else {
        return Ok(Value::Null);
    };

    match method {
        "symbol" => {
            let value = if i >= 2 && d.word(i - 1) == "." {
                index.specialize(&index.receiver(u, i - 2), &s.owner, &s.signature)
            } else {
                s.signature.clone()
            };
            Ok(json!({"name":s.name,"signature":value,"range":d.token_range(i)}))
        }
        "location" => Ok(json!([s.uri, docs[&s.uri].token_range(s.i)])),
        "uses" | "edits" => {
            let rename = method == "edits";
            let name = p["newName"].as_str().unwrap_or("");
            if rename
                && (!ident(name)
                    || index.symbols.iter().any(|x| x.name == name)
                    || language::completions()
                        .as_array()
                        .unwrap()
                        .iter()
                        .any(|v| v[0] == name))
            {
                return Err("Choose a fresh, non-reserved identifier");
            }
            let mut files = vec![];
            let mut buffers = std::collections::BTreeMap::new();
            for (uri, file) in &docs {
                if uri != u && !a.groups.get(u).is_some_and(|g| g.contains(uri)) {
                    continue;
                }
                let mut ranges = vec![];
                let mut offsets = vec![];
                for (j, w) in file.words.iter().enumerate() {
                    let word = file.word(j);
                    if word != s.name && (rename || !index.alias_for(uri, word, s)) {
                        continue;
                    }
                    if index
                        .resolve(uri, j)
                        .is_some_and(|x| x.uri == s.uri && x.i == s.i)
                    {
                        ranges.push(json!([file.token_range(j), uri == &s.uri && j == s.i]));
                        offsets.push(w.start..w.end);
                    }
                }
                if rename {
                    if let Some(path) = crate::document::path(uri) {
                        let mut source = file.text.clone();
                        for range in offsets.into_iter().rev() {
                            source.replace_range(range, name);
                        }
                        buffers.insert(path, source);
                    }
                }
                if !ranges.is_empty() {
                    files.push(json!([uri, file.version, ranges]));
                }
            }
            if rename {
                super::rename::checked(&buffers, u)?;
            }
            Ok(json!({"name":s.name,"files":files}))
        }
        _ => Err("Unsupported request"),
    }
}
