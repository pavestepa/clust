use crate::{analysis::Documents, document::Document};
use std::collections::{BTreeMap, BTreeSet};

fn type_at(d: &Document, i: usize) -> String {
    let mut end = i;
    if d.word(end) == "shared" {
        end += 1;
    }
    if d.word(end) == "{" || d.word(end + 1) == "<" {
        if d.word(end) != "{" {
            end += 1;
        }
        let mut depth = 0;
        for j in end..d.words.len() {
            match d.word(j) {
                "{" | "<" => depth += 1,
                "}" | ">" => depth -= 1,
                ">>" => depth -= 2,
                ";" => break,
                _ => {}
            }
            if depth <= 0 {
                end = j;
                break;
            }
        }
    }
    if let (Some(a), Some(b)) = (d.words.get(i), d.words.get(end)) {
        d.text[a.start..b.end].to_string()
    } else {
        d.word(i).into()
    }
}

// Keep field paths scoped to their callback. Two shared values can use the
// same field names without having the same type.
fn shared_fields(d: &Document, start: usize, literal: bool) -> Vec<(String, String)> {
    let mut fields = Vec::new();
    let mut path = Vec::new();
    for i in start + 1..d.words.len() {
        if d.word(i) == "}" {
            if path.pop().is_none() {
                break;
            }
        } else if ident(d.word(i)) && d.word(i + 1) == ":" {
            path.push(d.word(i));
            if d.word(i + 2) == "{" {
                continue;
            }
            let ty = match d.word(i + 2) {
                n if !literal => n,
                "true" | "false" => "bool",
                n if n.ends_with("u64") => "u64",
                _ => "i32",
            };
            fields.push((path.join("."), ty.into()));
            path.pop();
        }
    }
    fields
}

fn signature_end(d: &Document, i: usize) -> usize {
    let mut level = 0;
    for j in i + 1..d.words.len() {
        match d.word(j) {
            "(" => level += 1,
            ")" => level -= 1,
            "{" | ";" if level <= 0 => return j,
            _ => {}
        }
    }
    d.words.len()
}

pub fn ident(s: &str) -> bool {
    let mut b = s.bytes();
    b.next()
        .is_some_and(|c| c.is_ascii_alphabetic() || c == b'_')
        && b.all(|c| c.is_ascii_alphanumeric() || c == b'_')
}
#[derive(Clone)]
pub struct Symbol {
    pub uri: String,
    pub i: usize,
    pub name: String,
    pub kind: u8,
    pub owner: String,
    pub scope: usize,
    pub limit: usize,
    pub fields: Vec<(String, String)>,
    pub ty: String,
    pub signature: String,
    pub params: Vec<String>,
    pub public: bool,
}
type Bindings = BTreeMap<String, (Vec<String>, String)>;

pub struct Index<'a> {
    pub docs: &'a Documents,
    pub symbols: Vec<Symbol>,
    bases: BTreeMap<String, String>,
    pub modules: BTreeMap<String, Vec<String>>,
    imports: BTreeMap<String, Bindings>,
    globs: BTreeMap<String, Vec<Vec<String>>>,
}
impl<'a> Index<'a> {
    pub fn new(
        docs: &'a Documents,
        group: Option<&BTreeSet<String>>,
        uri: &str,
        root: Option<&std::path::Path>,
    ) -> Self {
        let mut symbols = vec![];
        let mut bases = BTreeMap::new();
        for (u, d) in docs {
            if u != uri && !group.is_some_and(|g| g.contains(u)) {
                continue;
            }
            let mut skip_to = 0;
            let mut interfaces = BTreeSet::new();
            let mut owners = std::collections::BTreeMap::new();
            for (i, w) in d.words.iter().enumerate() {
                let name = d.word(i);
                if i < skip_to || !ident(name) {
                    continue;
                }
                let prev = d.word(i.wrapping_sub(1));
                let next = d.word(i + 1);
                if prev == "var" && next == ";" {
                    continue;
                }
                let owner = owners.get(&w.scope).cloned().unwrap_or_else(String::new);
                if prev == "extend" {
                    if let Some(j) =
                        (i + 1..d.words.len()).find(|&j| matches!(d.word(j), "{" | ";"))
                    {
                        owners.insert(j + 1, name.to_string());
                    }
                    continue;
                }
                let kind = match prev {
                    "class" | "interface" | "enum" | "struct" | "type" => 7,
                    "fn" if !owner.is_empty() => 2,
                    "fn" => 3,
                    _ if next == "=>" && matches!(prev, "(" | "," | "=") => 6,
                    "var" | "let" if name != "self" => 6,
                    _ if !owner.is_empty() && next == "(" => 2,
                    _ if !owner.is_empty() && next == ":" => 5,
                    _ => continue,
                };
                let mut s = Symbol {
                    uri: u.clone(),
                    i,
                    name: name.into(),
                    kind,
                    owner,
                    scope: w.scope,
                    limit: d.words.len(),
                    fields: vec![],
                    ty: String::new(),
                    signature: name.into(),
                    params: vec![],
                    public: interfaces.contains(&w.scope)
                        || prev == "pub"
                        || d.word(i.wrapping_sub(2)) == "pub"
                        || kind == 6,
                };
                if kind == 7
                    && ((prev == "type" && next == "=") || (prev == "class" && next == ":"))
                {
                    s.ty = type_at(d, i + 2);
                    bases.insert(name.to_string(), s.ty.clone());
                    s.signature = format!("{prev} {name} {next} {}", s.ty);
                }
                if kind == 7 && prev != "type" {
                    if let Some(j) =
                        (i + 1..d.words.len()).find(|&j| matches!(d.word(j), "{" | ";"))
                    {
                        if d.word(j) == "{" {
                            owners.insert(j + 1, name.to_string());
                            if prev == "interface" {
                                interfaces.insert(j + 1);
                            }
                        }
                    }
                }
                if matches!(kind, 2 | 3) {
                    let end = signature_end(d, i);
                    skip_to = end;
                    if end > i + 1 {
                        s.signature = d.text[w.start..d.words[end - 1].end].into();
                        let mut level = 0;
                        for j in i + 1..end {
                            match d.word(j) {
                                "(" => level += 1,
                                ")" => level -= 1,
                                "->" | ":" if level == 0 => {
                                    if d.word(j + 1) == "async" {
                                        s.ty = if j + 2 < end {
                                            type_at(d, j + 2)
                                        } else {
                                            "()".into()
                                        };
                                    } else {
                                        s.ty = type_at(d, j + 1);
                                    }
                                }
                                ":" if level == 1 && j > 0 => {
                                    let param = d.word(j - 1);
                                    if ident(param) && d.words[j].scope == w.scope {
                                        let prefix = if j >= 2 && d.word(j - 2) == "var" {
                                            "var "
                                        } else {
                                            ""
                                        };
                                        s.params.push(format!(
                                            "{prefix}{param}: {}",
                                            type_at(d, j + 1)
                                        ));
                                        let mut p = s.clone();
                                        p.i = j - 1;
                                        p.kind = 6;
                                        p.owner.clear();
                                        p.scope = end + 1;
                                        p.name = param.into();
                                        p.ty = type_at(d, j + 1);
                                        if d.word(j + 1) == "shared" && d.word(j + 2) == "{" {
                                            p.fields = shared_fields(d, j + 2, false);
                                        }
                                        p.signature = format!("{param}: {}", p.ty);
                                        symbols.push(p);
                                    }
                                }
                                _ => {}
                            }
                        }
                    }
                } else if next == ":"
                    || kind == 6 && next == "=" && d.word(i + 3) == "." && d.word(i + 4) == "new"
                {
                    s.ty = type_at(d, i + 2);
                    s.signature = format!("{name}: {}", s.ty);
                }
                if kind == 6 && d.word(i + 2) == "shared" && d.word(i + 3) == "{" {
                    s.fields = shared_fields(d, i + 3, next == "=");
                }
                if kind == 6 && next == "=" {
                    let value = d.word(i + 2);
                    match value {
                        "shared" => {
                            s.ty = match d.word(i + 3) {
                                "{" => "shared".into(),
                                "true" | "false" => "shared bool".into(),
                                n if n.ends_with("u64") => "shared u64".into(),
                                _ => "shared i32".into(),
                            }
                        }
                        "[" => s.ty = "Array".into(),
                        n if n.starts_with('"') => s.ty = "string".into(),
                        n if d.word(i + 3) == "{" => s.ty = n.into(),
                        _ => {}
                    }
                    if !s.ty.is_empty() {
                        s.signature = format!("{name}: {}", s.ty);
                    }
                }
                if kind == 6 && next == "=>" {
                    // A shorthand callback parameter stops at the end of its expression.
                    let mut depth = 0;
                    for k in i + 2..d.words.len() {
                        match d.word(k) {
                            ")" | "]" | "}" | "," | ";" if depth == 0 => {
                                s.limit = k;
                                break;
                            }
                            "(" | "[" | "{" => depth += 1,
                            ")" | "]" | "}" => depth -= 1,
                            _ => {}
                        }
                    }
                    if i >= 4 && d.word(i - 3) == "." && matches!(d.word(i - 2), "read" | "edit") {
                        let receiver = d.word(i - 4);
                        if let Some(cell) = symbols.iter().rev().find(|s| {
                            s.uri == *u && s.name == receiver && Self::ancestor(d, w.scope, s.scope)
                        }) {
                            s.fields = cell.fields.clone();
                            if let Some(payload) = cell.ty.strip_prefix("shared ") {
                                s.ty = payload.into();
                                s.signature = format!("{name}: {payload}");
                            }
                        }
                    }
                }
                symbols.push(s);
            }
        }
        let mut modules = BTreeMap::new();
        let mut imports = BTreeMap::<String, BTreeMap<_, _>>::new();
        let mut globs = BTreeMap::<String, Vec<_>>::new();
        if let Some(root) = root {
            if let Some(dir) = root.parent() {
                for (u, d) in docs {
                    if u != uri && !group.is_some_and(|g| g.contains(u)) {
                        continue;
                    }
                    let Some(path) = crate::document::path(u) else {
                        continue;
                    };
                    let Ok(relative) = path.strip_prefix(dir) else {
                        continue;
                    };
                    let mut parts: Vec<String> = relative
                        .with_extension("")
                        .iter()
                        .map(|p| p.to_string_lossy().into_owned())
                        .collect();
                    if path == root {
                        parts.clear();
                    } else if parts.last().is_some_and(|s| s == "mod") {
                        parts.pop();
                    }
                    for binding in &d.imports {
                        let Some(mut target) =
                            absolute(&parts, binding.path.iter().map(String::as_str))
                        else {
                            continue;
                        };
                        if binding.glob {
                            globs.entry(u.clone()).or_default().push(target);
                        } else if let Some(name) = target.pop() {
                            let alias = binding.alias.clone().unwrap_or_else(|| name.clone());
                            imports
                                .entry(u.clone())
                                .or_default()
                                .insert(alias, (target, name));
                        }
                    }
                    modules.insert(u.clone(), parts);
                }
            }
        }
        Self {
            modules,
            imports,
            globs,
            docs,
            symbols,
            bases,
        }
    }
    pub fn checked(&mut self, a: &crate::analysis::Analysis) {
        for s in &mut self.symbols {
            if s.kind != 6 || !a.current(&s.uri, &self.docs[&s.uri]) {
                continue;
            }
            if let Some(ty) = a.checked.get(&s.uri).and_then(|m| m.get(&s.i)) {
                if self.docs[&s.uri].word(s.i + 1) != ":" {
                    s.ty = ty.clone();
                    s.signature = format!("{}: {ty}", s.name);
                }
            }
        }
    }
    pub fn lineage(&self, ty: &str) -> Vec<String> {
        let mut result = vec![];
        let mut next = ty;
        loop {
            let name = next.split('<').next().unwrap().trim();
            if name.is_empty() || result.iter().any(|s| s == name) {
                break;
            }
            result.push(name.to_string());
            let Some(base) = self.bases.get(name) else {
                break;
            };
            next = base;
        }
        result
    }
    pub fn ancestor(d: &Document, mut scope: usize, target: usize) -> bool {
        while scope != 0 && scope != target {
            scope = d.words[scope - 1].scope;
        }
        scope == target
    }
    pub fn callback_fields(&self, u: &str, i: usize) -> Vec<(String, String)> {
        let d = &self.docs[u];
        let mut j = i;
        while j >= 2 && d.word(j - 1) == "." {
            j -= 2;
        }
        let Some(s) = self.local(u, j, d.word(j)) else {
            return vec![];
        };
        if d.word(s.i + 1) != "=>" {
            return vec![];
        }
        let prefix = (j + 2..=i)
            .step_by(2)
            .map(|k| format!("{}.", d.word(k)))
            .collect::<String>();
        let mut fields = BTreeMap::new();
        for (path, ty) in &s.fields {
            if let Some(key) = path.strip_prefix(&prefix) {
                if let Some((head, _)) = key.split_once('.') {
                    fields.insert(head.into(), "record".into());
                } else {
                    fields.insert(key.into(), ty.clone());
                }
            }
        }
        fields.into_iter().collect()
    }
    pub fn receiver(&self, u: &str, i: usize) -> String {
        let d = &self.docs[u];
        let name = d.word(i);
        if name == "self" {
            return self
                .symbols
                .iter()
                .filter(|s| {
                    s.uri == u
                        && s.kind == 2
                        && s.i < i
                        && Self::ancestor(d, d.words[i].scope, s.scope)
                })
                .max_by_key(|s| s.i)
                .map_or(String::new(), |s| s.owner.clone());
        }
        if i >= 2 && d.word(i - 1) == "." && matches!(d.word(i - 2), "crate" | "super") {
            return name.into();
        }
        // Walk the chain backwards, then apply member results left to right.
        let mut chain = Vec::new();
        let mut j = i;
        loop {
            if d.word(j) == ")" {
                let mut depth = 1;
                while j > 0 && depth > 0 {
                    j -= 1;
                    match d.word(j) {
                        ")" => depth += 1,
                        "(" => depth -= 1,
                        _ => {}
                    }
                }
                if j == 0 {
                    return String::new();
                }
                j -= 1;
            }
            if j < 2 || d.word(j - 1) != "." {
                break;
            }
            chain.push(d.word(j));
            j -= 2;
        }
        let root = d.word(j);
        let mut ty = if root == "self" && j != i {
            self.receiver(u, j)
        } else if root.starts_with('"') {
            "string".into()
        } else if let Some(s) = self.local(u, j, root) {
            s.ty.clone()
        } else if d.word(j + 1) == "(" {
            self.resolve(u, j)
                .filter(|s| s.kind == 3)
                .map_or(String::new(), |s| s.ty.clone())
        } else {
            root.into()
        };
        for member in chain.into_iter().rev() {
            if member == "new" {
                continue;
            }
            if let Some(sig) = crate::builtins::members(&ty)
                .iter()
                .find(|v| v.split('(').next() == Some(member))
            {
                ty = sig
                    .split_once("): ")
                    .map_or(String::new(), |(_, value)| value.into());
            } else if let Some(s) = self.member(&ty, member) {
                ty = self.specialize(&ty, &s.owner, &s.ty);
            } else {
                return String::new();
            }
        }
        ty
    }
    pub fn specialize(&self, ty: &str, owner: &str, text: &str) -> String {
        let Some(arg) = ty
            .strip_prefix(owner)
            .and_then(|v| v.strip_prefix('<'))
            .and_then(|v| v.strip_suffix('>'))
        else {
            return text.into();
        };
        let Some(s) = self.symbols.iter().find(|s| s.name == owner && s.kind == 7) else {
            return text.into();
        };
        let d = &self.docs[&s.uri];
        if d.word(s.i + 1) != "<" || d.word(s.i + 3) != ">" {
            return text.into();
        }
        let key = d.word(s.i + 2);
        let mut result = String::new();
        let mut start = 0;
        for (i, c) in text.char_indices() {
            if !c.is_ascii_alphanumeric() && c != '_' {
                let word = &text[start..i];
                result.push_str(if word == key { arg } else { word });
                result.push(c);
                start = i + c.len_utf8();
            }
        }
        result.push_str(if &text[start..] == key {
            arg
        } else {
            &text[start..]
        });
        result
    }
    fn member(&self, ty: &str, name: &str) -> Option<&Symbol> {
        for owner in self.lineage(ty) {
            let mut candidates = self
                .symbols
                .iter()
                .filter(|s| s.name == name && s.owner == owner);
            if let Some(first) = candidates.next() {
                return candidates.next().is_none().then_some(first);
            }
        }
        None
    }
    fn local(&self, u: &str, i: usize, name: &str) -> Option<&Symbol> {
        let d = &self.docs[u];
        self.symbols
            .iter()
            .filter(|s| {
                s.uri == u
                    && s.name == name
                    && s.kind == 6
                    && s.i <= i
                    && i < s.limit
                    && Self::ancestor(d, d.words[i].scope, s.scope)
            })
            .max_by_key(|s| s.i)
    }
    pub fn alias_for(&self, uri: &str, word: &str, s: &Symbol) -> bool {
        self.imports
            .get(uri)
            .and_then(|m| m.get(word))
            .is_some_and(|(path, name)| name == &s.name && self.modules.get(&s.uri) == Some(path))
    }
    pub fn visible_name<'b>(&'b self, uri: &str, s: &'b Symbol) -> Option<&'b str> {
        let target = self.modules.get(&s.uri)?;
        if let Some(bindings) = self.imports.get(uri) {
            for (alias, (path, name)) in bindings {
                if path == target && name == &s.name {
                    return Some(alias);
                }
            }
        }
        self.globs.get(uri)?.contains(target).then_some(&s.name)
    }
    pub fn module_at(&self, u: &str, i: usize) -> Option<&str> {
        let d = &self.docs[u];
        if !ident(d.word(i)) {
            return None;
        }
        let mut first = i;
        while first >= 2 && d.word(first - 1) == "." && ident(d.word(first - 2)) {
            first -= 2;
        }
        let head = d.word(first);
        if self.local(u, first, head).is_some()
            || (head == "self" && (first == 0 || d.word(first - 1) != "use"))
        {
            return None;
        }
        let path = if let Some((parent, original)) = self.imports.get(u).and_then(|m| m.get(head)) {
            let mut prefix = parent.clone();
            prefix.push(original.clone());
            module_path(&prefix, d, first + 2, i + 1)?
        } else {
            module_path(self.modules.get(u)?, d, first, i + 1)?
        };
        self.modules
            .iter()
            .find(|(_, parts)| **parts == path)
            .map(|(uri, _)| uri.as_str())
    }
    fn exported(&self, path: &[String], name: &str) -> Option<&Symbol> {
        self.symbols.iter().find(|s| {
            s.public
                && s.kind != 6
                && s.owner.is_empty()
                && s.name == name
                && self.modules.get(&s.uri).is_some_and(|p| p == path)
        })
    }
    pub fn resolve(&self, u: &str, i: usize) -> Option<&Symbol> {
        let d = &self.docs[u];
        let name = d.word(i);
        if let Some(s) = self.symbols.iter().find(|s| s.uri == u && s.i == i) {
            return Some(s);
        }
        if i >= 2 && d.word(i - 1) == "." {
            if let Some(module) = self.module_at(u, i - 2) {
                return self.exported(&self.modules[module], name);
            }
            let ty = self.receiver(u, i - 2);
            if let Some(s) = self.member(&ty, name) {
                return Some(s);
            }
            return None;
        }
        if let Some(s) = self.local(u, i, name) {
            return Some(s);
        }
        if let Some((path, original)) = self.imports.get(u).and_then(|m| m.get(name)) {
            return self.exported(path, original);
        }
        if let Some(s) = self
            .symbols
            .iter()
            .find(|s| s.uri == u && s.name == name && s.kind != 6 && s.owner.is_empty())
        {
            return Some(s);
        }
        let mut matches = self
            .globs
            .get(u)?
            .iter()
            .filter_map(|path| self.exported(path, name));
        let found = matches.next()?;
        matches.next().is_none().then_some(found)
    }
}
fn module_path(base: &[String], d: &Document, first: usize, end: usize) -> Option<Vec<String>> {
    absolute(base, (first..end).step_by(2).map(|j| d.word(j)))
}
fn absolute<'a>(base: &[String], segments: impl Iterator<Item = &'a str>) -> Option<Vec<String>> {
    let mut path = base.to_vec();
    for segment in segments {
        match segment {
            "crate" => path.clear(),
            "self" => {}
            "super" => {
                path.pop()?;
            }
            name if ident(name) => path.push(name.into()),
            _ => return None,
        }
    }
    Some(path)
}
#[cfg(test)]
mod tests {
    use super::*;
    fn check(text: &str, f: impl FnOnce(&Index, &Document)) {
        let doc = Document::new(text.into(), Some(1));
        let files = Documents::from([("test".into(), doc.clone())]);
        f(&Index::new(&files, None, "test", None), &doc);
    }
    #[test]
    fn inherited_and_extended_members_through_aliases() {
        check("class Base { pub fn value(self): i32 {} } class Child: Base {} type Alias = Child; extend Child { pub fn count(self): i32 {} } fn test(v:Alias){ v.value(); v.count(); }",|index,d|{
            for (method,owner) in [("value","Base"),("count","Child")] {
                let i=(0..d.words.len()).rfind(|&i|d.word(i)==method).unwrap();
                assert_eq!(index.resolve("test",i).unwrap().owner,owner);
            }
        });
    }
    #[test]
    fn generic_chain_uses_the_receivers_type_argument() {
        check("struct Box<T> { pub fn get(self): T {} } fn use_box(v:Box<string>){ v.get().slice(0,1); }",|index,d|{
            let i=(0..d.words.len()).find(|&i|d.word(i)=="slice").unwrap();
            assert_eq!(index.receiver("test",i-2),"string");
        });
    }
    #[test]
    fn interface_and_private_members_are_distinct() {
        check(
            "interface Read { fn get(self): i32; } struct Item { id:i32 }",
            |index, _| {
                assert!(index.member("Read", "get").unwrap().public);
                assert!(!index.member("Item", "id").unwrap().public);
            },
        );
    }
    #[test]
    fn callback_scope_does_not_shadow_the_following_statement() {
        check(
            "fn f(){let x=2;let n=shared 1;n.read(x=>x);return x;}",
            |index, d| {
                let uses: Vec<_> = (0..d.words.len()).filter(|&i| d.word(i) == "x").collect();
                assert_eq!(index.resolve("test", uses[2]).unwrap().i, uses[1]);
                assert_eq!(index.resolve("test", uses[3]).unwrap().i, uses[0]);
            },
        );
    }
    #[test]
    fn unfinished_chains_and_alias_cycles_terminate() {
        check("type A = B; type B = A; fn f(x:A){x.", |index, d| {
            assert_eq!(index.lineage("A"), ["A", "B"]);
            assert_eq!(index.receiver("test", d.words.len() - 2), "A");
        });
    }
}
