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
                tokens.windows(2).any(|p|matches!(p[0].kind,crate::lexer::TokenKind::Symbol(".")) && matches!(&p[1].kind,crate::lexer::TokenKind::Word(w) if matches!(w.as_str(),"push"|"pop"|"reserve"|"capacity"|"clear"|"drop_last"|"at"|"set"|"at_mut"|"len")))) {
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
            ("option", include_str!("../../../../../stdlib/option.cl")),
            ("result", include_str!("../../../../../stdlib/result.cl")),
            ("vec", include_str!("../../../../../stdlib/vec.cl")),
            ("char", include_str!("../../../../../stdlib/char.cl")),
            ("string", include_str!("../../../../../stdlib/string.cl")),
            ("weak", include_str!("../../../../../stdlib/weak.cl")),
            ("fs", include_str!("../../../../../stdlib/fs.cl")),
            ("bytes", include_str!("../../../../../stdlib/bytes.cl")),
            ("http", include_str!("../../../../../stdlib/http.cl")),
            ("json", include_str!("../../../../../stdlib/json.cl")),
            ("net", include_str!("../../../../../stdlib/net.cl")),
            ("math", include_str!("../../../../../stdlib/math.cl")),
            ("time", include_str!("../../../../../stdlib/time.cl")),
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
