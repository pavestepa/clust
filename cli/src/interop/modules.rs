use super::*;
pub(super) use crate::application::module;
use std::fs;
pub(super) fn emit(
    dir: &Path,
    source: &str,
    deps: &BTreeSet<String>,
    files: &mut BTreeSet<PathBuf>,
) -> Result<String, String> {
    let t = tokens::mixed(source)?;
    let mut roots = deps.clone();
    roots.extend(["std", "core", "crate", "super", "Self"].map(str::to_owned));
    for w in t.windows(2) {
        if w[0] == "mod" {
            roots.insert(w[1].into());
        }
    }
    let mut out = String::new();
    let mut start = 0;
    for i in 0..t.len().saturating_sub(2) {
        if t[i] != "mod" || t[i + 2] != ";" {
            continue;
        }
        let name = t[i + 1];
        let Some(path) = module(dir, name)? else {
            return Err(format!(
                "missing mixed module '{name}' in {}",
                dir.display()
            ));
        };
        let path = path.canonicalize().map_err(|e| e.to_string())?;
        if !files.insert(path.clone()) {
            return Err(format!("recursive module {}", path.display()));
        }
        let public = i > 0 && t[i - 1] == "pub";
        out.push_str(&lower::source(
            &t[start..if public { i - 1 } else { i }],
            &roots,
        )?);
        let vis = if public { "pub " } else { "" };
        if path.extension().is_some_and(|e| e == "rs") {
            out.push_str(&format!("{vis}mod {name};\n"));
        } else {
            let body = emit(
                &dir.join(name),
                &fs::read_to_string(path).map_err(|e| e.to_string())?,
                deps,
                files,
            )?;
            out.push_str(&format!("{vis}mod {name} {{ {body} }}\n"));
        }
        start = i + 3;
    }
    out.push_str(&lower::source(&t[start..], &roots)?);
    Ok(out)
}
