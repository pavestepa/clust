//! A UTF-8 slice descriptor borrows static bytes or owns a growable buffer.
//! The high length bit distinguishes the two representations.
use crate::hir::Type;
use crate::mir::Function;

pub(super) fn is_string(ty: &Type) -> bool {
    matches!(ty, Type::Class {name,..} if name == "$core_string")
}

pub(super) fn method(f: &Function) -> Option<&str> {
    let method = f.name.strip_prefix("$core_string.")?;
    matches!(
        method,
        "$init"
            | "len"
            | "is_empty"
            | "byte_at"
            | "at"
            | "clear"
            | "$drop"
            | "append"
            | "push"
            | "append_string"
    )
    .then_some(method)
}

pub(super) fn definition(
    method: &str,
    id: usize,
    declarations: &mut std::collections::BTreeSet<String>,
) -> String {
    let slice = "{ ptr, i64 }";
    match method {
        "clear" | "$drop" => {
            declarations.insert("declare void @free(ptr)".into());
            format!("define internal i8 @clust.f{id}(ptr %fault, ptr %self) {{\n  %old = load {slice}, ptr %self\n  %tag = extractvalue {slice} %old, 1\n  %owned = icmp slt i64 %tag, 0\n  br i1 %owned, label %release, label %done\nrelease:\n  %data = extractvalue {slice} %old, 0\n  %base = getelementptr i8, ptr %data, i64 -8\n  call void @free(ptr %base)\n  br label %done\ndone:\n  store {slice} zeroinitializer, ptr %self\n  ret i8 0\n}}\n")
        }
        "append" | "push" | "append_string" => {
            declarations.insert("declare ptr @realloc(ptr, i64)".into());
            declarations.insert("declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1 immarg)".into());
            declarations.insert("declare void @llvm.memmove.p0.p0.i64(ptr, ptr, i64, i1 immarg)".into());
            declarations.insert(include_str!("string_append.ll").into());
            if method == "push" {
                declarations.insert(include_str!("string_push.ll").into());
                return format!("define internal i8 @clust.f{id}(ptr %fault, ptr %self, i32 %code) {{\n  call void @clust.string.push(ptr %fault, ptr %self, i32 %code)\n  ret i8 0\n}}\n");
            }
            let (arg,load) = if method == "append" { (format!("{slice} %text"),String::new()) } else {("ptr %other".into(),format!("  %text = load {slice}, ptr %other\n"))};
            format!("define internal i8 @clust.f{id}(ptr %fault, ptr %self, {arg}) {{\n{load}  %data = extractvalue {slice} %text, 0\n  %tag = extractvalue {slice} %text, 1\n  %length = and i64 %tag, 9223372036854775807\n  call void @clust.string.append(ptr %fault, ptr %self, ptr %data, i64 %length)\n  ret i8 0\n}}\n")
        }
        "$init" => format!("define internal i8 @clust.f{id}(ptr %fault, ptr %self, {slice} %text) {{\n  store {slice} %text, ptr %self\n  ret i8 0\n}}\n"),
        "len" | "is_empty" => {
            let (ty, result) = if method == "len" {
                ("i64", "ret i64 %length")
            } else {
                ("i1", "%empty = icmp eq i64 %length, 0\n  ret i1 %empty")
            };
            format!("define internal {ty} @clust.f{id}(ptr %fault, ptr %self) {{\n  %value = load {slice}, ptr %self\n  %tag = extractvalue {slice} %value, 1\n  %length = and i64 %tag, 9223372036854775807\n  {result}\n}}\n")
        }
        _ => {
            format!("define internal i8 @clust.f{id}(ptr %fault, ptr %self, i64 %index) {{\n  %value = load {slice}, ptr %self\n  %tag = extractvalue {slice} %value, 1\n  %length = and i64 %tag, 9223372036854775807\n  %ok = icmp ult i64 %index, %length\n  br i1 %ok, label %read, label %error\nread:\n  %data = extractvalue {slice} %value, 0\n  %address = getelementptr i8, ptr %data, i64 %index\n  %byte = load i8, ptr %address\n  ret i8 %byte\nerror:\n  store i1 true, ptr %fault\n  ret i8 0\n}}\n")
        }
    }
}
