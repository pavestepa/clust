use crate.ir_format.{fmt2};
// An owned String keeps the ownership bit in the high bit of its byte count.
// Only growing the suffix materializes a writable allocation.
use core.string.String;
use crate.ir_text.number;
use crate.ir_module.Module;
use crate.construction_state.method;

pub fn define(var m: Module, index: usize, name: String): bool {
    if method(name,String.new("clone")) || method(name,String.new("char_count")) || method(name,String.new("equals")) || method(name,String.new("write")) ||
        method(name,String.new("matches_at")) || method(name,String.new("starts_with")) ||
        method(name,String.new("ends_with")) || method(name,String.new("find")) ||
        method(name,String.new("contains")) || method(name,String.new("next_boundary")) ||
        method(name,String.new("append_range")) || method(name,String.new("trim")) ||
        method(name,String.new("split")) || method(name,String.new("replace")) {
        return false;
    }
    let len = method(name,String.new("len"));
    let empty = method(name,String.new("is_empty"));
    let result = if len {"i64"} else if empty {"i1"} else {"i8"};
    var out = fmt2("define internal ~ @clust.f~(ptr %fault, ptr %self",String.new(result),number(index));
    if method(name,String.new("$drop")) || method(name,String.new("clear")) {
        m.declare(String.new("declare void @free(ptr)"));
        out.append(") {\n  %old = load { ptr, i64 }, ptr %self\n  %tag = extractvalue { ptr, i64 } %old, 1\n");
        out.append("  %owned = icmp slt i64 %tag, 0\n  br i1 %owned, label %release, label %done\nrelease:\n");
        out.append("  %data = extractvalue { ptr, i64 } %old, 0\n  %base = getelementptr i8, ptr %data, i64 -8\n");
        out.append("  call void @free(ptr %base)\n  br label %done\ndone:\n  store { ptr, i64 } zeroinitializer, ptr %self\n  ret i8 0\n");
    } else if method(name,String.new("$init")) {
        out.append(", { ptr, i64 } %text) {\n  store { ptr, i64 } %text, ptr %self\n  ret i8 0\n");
    } else if len || empty || method(name,String.new("byte_at")) || method(name,String.new("at")) {
        if !len && !empty { out.append(", i64 %index"); }
        out.append(") {\n  %value = load { ptr, i64 }, ptr %self\n  %tag = extractvalue { ptr, i64 } %value, 1\n");
        out.append("  %length = and i64 %tag, 9223372036854775807\n");
        if len { out.append("  ret i64 %length\n"); }
        else if empty { out.append("  %empty = icmp eq i64 %length, 0\n  ret i1 %empty\n"); }
        else {
            out.append("  %ok = icmp ult i64 %index, %length\n  br i1 %ok, label %read, label %error\nread:\n");
            out.append("  %data = extractvalue { ptr, i64 } %value, 0\n  %address = getelementptr i8, ptr %data, i64 %index\n");
            out.append("  %byte = load i8, ptr %address\n  ret i8 %byte\nerror:\n  store i1 true, ptr %fault\n  ret i8 0\n");
        }
    } else if method(name,String.new("append")) || method(name,String.new("append_string")) || method(name,String.new("push")) {
        m.declare(String.new("declare ptr @realloc(ptr, i64)"));
        m.declare(String.new("declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1 immarg)"));
        m.declare(String.new("declare void @llvm.memmove.p0.p0.i64(ptr, ptr, i64, i1 immarg)"));
        m.declare(crate.ir_runtime.string_append());
        if method(name,String.new("push")) {
            m.declare(crate.ir_runtime.string_push());
            out.append(", i32 %code) {\n  call void @clust.string.push(ptr %fault, ptr %self, i32 %code)\n");
        } else {
            if method(name,String.new("append")) { out.append(", { ptr, i64 } %text) {\n"); }
            else { out.append(", ptr %other) {\n  %text = load { ptr, i64 }, ptr %other\n"); }
            out.append("  %data = extractvalue { ptr, i64 } %text, 0\n  %tag = extractvalue { ptr, i64 } %text, 1\n");
            out.append("  %length = and i64 %tag, 9223372036854775807\n  call void @clust.string.append(ptr %fault, ptr %self, ptr %data, i64 %length)\n");
        }
        out.append("  ret i8 0\n");
    } else { m.fail("reachable String operations require owned storage"); return true; }
    out.append("}\n");
    m.body.append_string(out);
    return true;
}
