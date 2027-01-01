// Lexical operations on POSIX paths. No filesystem access or symlink traversal.
use core.string.String;
use core.result.Result;

pub fn is_absolute(path: String): bool { return path.len() > 0 && path.at(0) == 47; }

pub fn join(base: String, child: String): String {
    if is_absolute(child) || base.is_empty() { return child.clone(); }
    var out = base.clone();
    if !child.is_empty() && !base.ends_with("/") { out.append("/"); }
    out.append_string(child);
    return out;
}

// All callers split at ASCII separators or the ends of a valid String.
fn part(path: String, start: usize, end: usize): String {
    return match core.utf8.decode_range(core.utf8.encode(path), start, end) {
        Result.Ok(value) => value,
        Result.Err(_) => { assert(false); String.new("") },
    };
}

fn trimmed_len(path: String): usize {
    var end = path.len();
    while end > 0 && path.at(end - 1) == 47 { end -= 1; }
    return end;
}

pub fn file_name(path: String): String {
    let end = trimmed_len(path);
    var start = end;
    while start > 0 && path.at(start - 1) != 47 { start -= 1; }
    return part(path, start, end);
}

pub fn parent(path: String): String {
    var end = trimmed_len(path);
    while end > 0 && path.at(end - 1) != 47 { end -= 1; }
    while end > 0 && path.at(end - 1) == 47 { end -= 1; }
    if end == 0 {
        if is_absolute(path) { return String.new("/"); }
        return String.new(".");
    }
    return part(path, 0, end);
}

pub fn extension(path: String): String {
    let file = file_name(path);
    var i = file.len();
    while i > 0 && file.at(i - 1) != 46 { i -= 1; }
    if i <= 1 { return String.new(""); }
    return part(file, i, file.len());
}

pub fn normalize(path: String): String {
    let rooted = is_absolute(path);
    let parts = path.split("/");
    var stack: Array<usize> = [];
    var i: usize = 0;
    while i < parts.len() {
        let item = parts.at(i);
        if item.equals(String.new("..")) {
            if stack.len() > 0 && !parts.at(stack.at(stack.len() - 1)).equals(String.new("..")) {
                stack.pop();
            } else if !rooted { stack.push(i); }
        } else if !item.is_empty() && !item.equals(String.new(".")) { stack.push(i); }
        i += 1;
    }
    var out = String.new("");
    if rooted { out.append("/"); }
    i = 0;
    while i < stack.len() {
        if i > 0 { out.append("/"); }
        out.append_string(parts.at(stack.at(i)));
        i += 1;
    }
    if out.is_empty() { out.append("."); }
    return out;
}
