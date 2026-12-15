//! Select the application source profile without importing a Rust parser.
use crate::project::Project;
use clust_frontend::{
    lexer::{lex, TokenKind},
    source::SourceId,
};
use std::{
    collections::BTreeSet,
    fs,
    path::{Path, PathBuf},
};

pub fn reject_application_rust(
    entry: &Path,
    source: &str,
    project: Option<&Project>,
) -> Result<(), String> {
    if project.is_some_and(|project| project.dependency_names().next().is_some()) {
        return Err("application Cargo dependencies are retired; use extern C and FFI".into());
    }
    if mixed(
        entry.parent().unwrap_or(Path::new(".")),
        source,
        &BTreeSet::new(),
        &mut BTreeSet::new(),
        true,
    )? {
        return Err("application Rust imports are retired; use extern C and FFI".into());
    }
    Ok(())
}

pub(crate) fn tokens(source: &str) -> Vec<&str> {
    lex(SourceId(0), source)
        .tokens
        .into_iter()
        .filter(|t| !matches!(t.kind, TokenKind::Newline | TokenKind::Eof))
        .map(|t| &source[t.span.start..t.span.end])
        .collect()
}

pub(crate) fn module(dir: &Path, name: &str) -> Result<Option<PathBuf>, String> {
    let candidates: Vec<_> = ["rs", "cl"]
        .into_iter()
        .flat_map(|ext| {
            [
                dir.join(format!("{name}.{ext}")),
                dir.join(name).join(format!("mod.{ext}")),
            ]
        })
        .filter(|path| path.is_file())
        .collect();
    match candidates.as_slice() {
        [] => Ok(None),
        [path] => Ok(Some(path.clone())),
        _ => Err(format!("ambiguous module '{name}' in {}", dir.display())),
    }
}

pub(crate) fn mixed(
    dir: &Path,
    source: &str,
    deps: &BTreeSet<String>,
    seen: &mut BTreeSet<PathBuf>,
    include_explicit_rust: bool,
) -> Result<bool, String> {
    let t = tokens(source);
    if include_explicit_rust && t.windows(2).any(|pair| pair == ["extern", "\"Rust\""]) {
        return Ok(true);
    }
    for (i, word) in t.iter().enumerate() {
        if t.get(i + 1) == Some(&"!")
            && matches!(t.get(i + 2), Some(&"(" | &"[" | &"{"))
            && word.starts_with(|c: char| c.is_alphabetic() || c == '_')
            && !matches!(*word, "return" | "if" | "while" | "async")
        {
            return Ok(true);
        }
        if *word == "#" && t.get(i + 1) == Some(&"[") && t.get(i + 2) == Some(&"derive") {
            return Ok(true);
        }
        if (*word == "std" || deps.contains(*word)) && t.get(i + 1) == Some(&".") {
            return Ok(true);
        }
        if *word == "mod" && t.get(i + 2) == Some(&";") {
            let name = t[i + 1];
            if let Some(path) = module(dir, name)? {
                if path.extension().is_some_and(|e| e == "rs") {
                    return Ok(true);
                }
                let path = path.canonicalize().map_err(|e| e.to_string())?;
                if seen.insert(path.clone())
                    && mixed(
                        &dir.join(name),
                        &fs::read_to_string(path).map_err(|e| e.to_string())?,
                        deps,
                        seen,
                        include_explicit_rust,
                    )?
                {
                    return Ok(true);
                }
            }
        }
    }
    Ok(false)
}
