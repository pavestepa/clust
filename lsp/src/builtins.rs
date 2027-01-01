// Source-level signatures. Keep compiler-internal names out of the editor.
use serde_json::{json, Value};

pub const KEYWORDS:&str="class struct type interface enum extend fn pub new self var let if else while for in match return mod use extern weak async shared unsafe break continue const static as where super true false";
pub const TYPES: &str =
    "string Array bool char i8 i16 i32 i64 i128 isize u8 u16 u32 u64 u128 usize f32 f64";
pub const DERIVES: &[(&str, &str)] = &[
    ("Copy", "Clone automatically on assignment."),
    (
        "Eq",
        "Compare fields or the active enum payload for equality.",
    ),
];

pub fn members(ty: &str) -> Vec<String> {
    let list: &[&str] = match ty.split(['<', ' ']).next().unwrap_or("") {
        "shared" => &["read(snapshot => result): R", "edit(draft => ()): ()"],
        "string" => &[
            "len(): usize",
            "is_empty(): bool",
            "at(index: usize): u8",
            "byte_at(index: usize): u8",
            "slice(start: usize, end: usize): string",
            "starts_with(prefix: string): bool",
            "ends_with(suffix: string): bool",
            "copy(): string",
        ],
        "Array" => &[
            "len(): usize",
            "capacity(): usize",
            "reserve(capacity: usize)",
            "push(value: T)",
            "pop(): Option<T>",
            "at(index: usize): T",
            "set(index: usize, value: T)",
            "clear()",
            "copy(): Array<T>",
        ],
        _ => &[],
    };
    let element = ty
        .strip_prefix("Array<")
        .and_then(|t| t.strip_suffix('>'))
        .unwrap_or("T");
    let mut methods: Vec<_> = list.iter().map(|s| s.replace('T', element)).collect();
    methods.push(format!("clone(): {ty}"));
    methods
}
pub fn completion(signature: &str) -> Value {
    let name = signature.split('(').next().unwrap();
    let doc = match name {
        "read" => "Read one consistent snapshot. The callback must be pure and terminating.",
        "edit" => "Publish the whole draft atomically. No I/O, suspension or nested shared access.",
        "slice" => "Byte offsets must lie on UTF-8 boundaries.",
        "copy" if signature.ends_with("string") => "Return the immutable string value.",
        "clone" => "Create an independent value. Copy types already clone on assignment.",
        "copy" => "Array elements must support Copy.",
        _ => "",
    };
    json!([name, 2, signature, doc])
}
