use super::*;

impl Loader<'_> {
    pub(super) fn builtin_requests(&self) -> BTreeSet<String> {
        let mut names = BTreeSet::new();
        for source in &self.sources {
            let tokens = crate::lexer::lex(SourceId(0), &source.text).tokens;
            if tokens
                .iter()
                .any(|t| matches!(&t.kind, crate::lexer::TokenKind::Word(w) if w == "weak"))
            {
                names.insert("weak".into());
            }
            if tokens.iter().any(|t| matches!(&t.kind, crate::lexer::TokenKind::Word(w) if w == "Array")) ||
                (tokens.iter().any(|t|matches!(t.kind,crate::lexer::TokenKind::Symbol("["))) &&
                tokens.windows(2).any(|p|matches!(p[0].kind,crate::lexer::TokenKind::Symbol(".")) && matches!(&p[1].kind,crate::lexer::TokenKind::Word(w) if super::arrays::vector_method(w)))) {
                names.insert("vec".into());
            }
            for window in tokens.windows(3) {
                use crate::lexer::TokenKind;
                if let [crate::lexer::Token {
                    kind: TokenKind::Word(root),
                    ..
                }, crate::lexer::Token {
                    kind: TokenKind::Symbol("."),
                    ..
                }, crate::lexer::Token {
                    kind: TokenKind::Word(name),
                    ..
                }] = window
                {
                    if root == "core" {
                        names.insert(name.clone());
                    }
                }
            }
        }
        for unit in self.units.values() {
            for item in &unit.items {
                if let ItemKind::Use(bindings) = &item.kind {
                    for binding in bindings {
                        if binding.path.first().is_some_and(|p| p == "core") {
                            names
                                .insert(binding.path.get(1).cloned().unwrap_or_else(|| "*".into()));
                        }
                    }
                }
            }
        }
        names
    }
}

impl Loader<'_> {
    pub(super) fn builtins(&mut self) {
        let sources = BTreeMap::from([
            ("intrinsic", crate::intrinsics::SOURCE),
            ("storage", include_str!("../storage.cl")),
            ("bytes", include_str!("../../../../../stdlib/bytes.cl")),
            (
                "calendar",
                include_str!("../../../../../stdlib/calendar.cl"),
            ),
            ("char", include_str!("../../../../../stdlib/char.cl")),
            ("cmp", include_str!("../../../../../stdlib/cmp.cl")),
            (
                "compress",
                include_str!("../../../../../stdlib/compress.cl"),
            ),
            ("crypto", include_str!("../../../../../stdlib/crypto.cl")),
            ("csv", include_str!("../../../../../stdlib/csv.cl")),
            ("env", include_str!("../../../../../stdlib/env.cl")),
            ("error", include_str!("../../../../../stdlib/error.cl")),
            ("fmt", include_str!("../../../../../stdlib/fmt.cl")),
            ("fs", include_str!("../../../../../stdlib/fs.cl")),
            ("hash", include_str!("../../../../../stdlib/hash.cl")),
            ("http", include_str!("../../../../../stdlib/http.cl")),
            ("io", include_str!("../../../../../stdlib/io.cl")),
            ("iter", include_str!("../../../../../stdlib/iter.cl")),
            ("json", include_str!("../../../../../stdlib/json.cl")),
            ("log", include_str!("../../../../../stdlib/log.cl")),
            ("map", include_str!("../../../../../stdlib/map.cl")),
            ("math", include_str!("../../../../../stdlib/math.cl")),
            ("net", include_str!("../../../../../stdlib/net.cl")),
            ("option", include_str!("../../../../../stdlib/option.cl")),
            ("path", include_str!("../../../../../stdlib/path.cl")),
            ("process", include_str!("../../../../../stdlib/process.cl")),
            ("profile", include_str!("../../../../../stdlib/profile.cl")),
            ("regex", include_str!("../../../../../stdlib/regex.cl")),
            ("result", include_str!("../../../../../stdlib/result.cl")),
            ("set", include_str!("../../../../../stdlib/set.cl")),
            ("sort", include_str!("../../../../../stdlib/sort.cl")),
            ("sql", include_str!("../../../../../stdlib/sql.cl")),
            ("strconv", include_str!("../../../../../stdlib/strconv.cl")),
            ("string", include_str!("../../../../../stdlib/string.cl")),
            ("sync", include_str!("../../../../../stdlib/sync.cl")),
            ("task", include_str!("../../../../../stdlib/task.cl")),
            (
                "template",
                include_str!("../../../../../stdlib/template.cl"),
            ),
            ("testing", include_str!("../../../../../stdlib/testing.cl")),
            ("time", include_str!("../../../../../stdlib/time.cl")),
            ("tls", include_str!("../../../../../stdlib/tls.cl")),
            ("url", include_str!("../../../../../stdlib/url.cl")),
            ("utf8", include_str!("../../../../../stdlib/utf8.cl")),
            ("vec", include_str!("../../../../../stdlib/vec.cl")),
            ("weak", include_str!("../../../../../stdlib/weak.cl")),
            ("xml", include_str!("../../../../../stdlib/xml.cl")),
        ]);
        let mut children = Symbols::new();
        loop {
            let requested = self.builtin_requests();
            let needed = sources
                .keys()
                .filter(|name| {
                    (requested.contains(**name) || requested.contains("*"))
                        && !children.contains_key(**name)
                })
                .map(|name| (*name).to_owned())
                .collect::<BTreeSet<_>>();
            if needed.is_empty() {
                break;
            }
            for name in needed {
                let id = vec!["core".into(), name.clone()];
                children.insert(
                    name.clone(),
                    Symbol {
                        canonical: String::new(),

                        module: Some(id.clone()),
                        restriction: None,
                        origin: Origin::Declaration,
                    },
                );
                self.file(
                    id,
                    self.root.join(format!("\0core.{name}")),
                    self.root.clone(),
                    sources[name.as_str()].into(),
                    Some(&name),
                );
            }
        }
        self.units.insert(
            vec!["core".into()],
            Unit {
                items: vec![],
                children,
            },
        );
    }
}
