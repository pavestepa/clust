pub use crate::pg::Row;
use serde::Deserialize;
use std::slice;

#[derive(Debug, Deserialize, PartialEq)]
#[serde(rename_all = "lowercase")]
pub enum Field {
    Title(String),
    Done(bool),
}

#[derive(Clone, Copy, Debug)]
pub enum Codec {
    Rust,
    Coli,
    Puro,
    #[cfg(target_os = "macos")]
    Arm64,
}

type Native = unsafe extern "C" fn(i64, i32, i32, i32, i32) -> i32;
extern "C" {
    fn coli_codec(ctx: i64, kind: i32, id: i32, done: i32, len: i32) -> i32;
    fn puro_codec(ctx: i64, kind: i32, id: i32, done: i32, len: i32) -> i32;
    #[cfg(target_os = "macos")]
    fn arm64_codec(ctx: i64, kind: i32, id: i32, done: i32, len: i32) -> i32;
}

// Call-scoped borrowed input and owned output. No pointer crosses an await.
struct Context<'a> {
    input: &'a [u8],
    output: Vec<u8>,
}

#[no_mangle]
unsafe extern "C" fn read_input(ctx: i64, dest: *mut u8, len: usize) -> i32 {
    let cx = &*(ctx as *const Context);
    assert_eq!(cx.input.len(), len);
    if len != 0 {
        std::ptr::copy_nonoverlapping(cx.input.as_ptr(), dest, len);
    }
    0
}

#[no_mangle]
unsafe extern "C" fn write_output(ctx: i64, src: *const u8, len: usize) -> i32 {
    let cx = &mut *(ctx as *mut Context);
    if len != 0 {
        cx.output.extend_from_slice(slice::from_raw_parts(src, len));
    }
    0
}

impl Codec {
    fn call(self, kind: i32, id: i32, done: bool, input: &[u8]) -> (i32, Vec<u8>) {
        let f: Native = match self {
            Self::Coli => coli_codec,
            Self::Puro => puro_codec,
            #[cfg(target_os = "macos")]
            Self::Arm64 => arm64_codec,
            Self::Rust => unreachable!(),
        };
        assert!(input.len() <= 1024);
        let mut cx = Context {
            input,
            output: Vec::new(),
        };
        let code = unsafe {
            f(
                &mut cx as *mut Context as i64,
                kind,
                id,
                done as i32,
                input.len() as i32,
            )
        };
        (code, cx.output)
    }

    pub fn decode(self, body: &[u8]) -> Option<Field> {
        if body.len() > 1024 {
            return None;
        }
        let field = if let Self::Rust = self {
            serde_json::from_slice(body).ok()?
        } else {
            match self.call(0, 0, false, body) {
                (1, data) => Field::Title(String::from_utf8(data).ok()?),
                (2, _) => Field::Done(true),
                (3, _) => Field::Done(false),
                _ => return None,
            }
        };
        if let Field::Title(s) = &field {
            if s.is_empty() || s.len() > 256 || s.bytes().any(|b| b < 32 && b != b'\n') {
                return None;
            }
        }
        Some(field)
    }

    pub fn encode(self, row: Option<&Row>, deleted: bool) -> Vec<u8> {
        if let Self::Rust = self {
            return match row {
                None => serde_json::to_vec(&serde_json::json!({"error": true})),
                Some(_) if deleted => serde_json::to_vec(&()),
                Some(value) => serde_json::to_vec(value),
            }
            .unwrap();
        }
        match row {
            None => self.call(3, 0, false, &[]),
            Some(_) if deleted => self.call(2, 0, false, &[]),
            Some(value) => self.call(1, value.id, value.done, value.title.as_bytes()),
        }
        .1
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn native_codecs_match_serde() {
        for codec in [
            Codec::Coli,
            Codec::Puro,
            #[cfg(target_os = "macos")]
            Codec::Arm64,
        ] {
            for id in [1, 16, 64, 256, 1024, i32::MAX] {
                for title in [
                    "a".to_string(),
                    "Task \"A\" 🌍\n\\".into(),
                    "\\".repeat(256),
                ] {
                    let body = serde_json::to_vec(&serde_json::json!({"title": title})).unwrap();
                    assert_eq!(codec.decode(&body), Some(Field::Title(title.clone())));
                    for done in [true, false] {
                        let row = Row {
                            id,
                            title: title.clone(),
                            done,
                        };
                        assert_eq!(
                            codec.encode(Some(&row), false),
                            serde_json::to_vec(&row).unwrap()
                        );
                        assert_eq!(codec.encode(Some(&row), true), b"null");
                        let flag = format!("{{\"done\":{done}}}");
                        assert_eq!(codec.decode(flag.as_bytes()), Some(Field::Done(done)));
                    }
                }
            }
            assert_eq!(codec.encode(None, false), br#"{"error":true}"#);
            for bad in [
                "",
                "{}",
                "{\"title\":\"\"}",
                "{\"title\":\"bad\\q\"}",
                "{\"done\":null}",
            ] {
                assert_eq!(codec.decode(bad.as_bytes()), None);
            }
        }
    }
}
