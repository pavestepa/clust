use core.string.{String, split, replace, trim, find, contains};
use core.option.{is_none, unwrap_or};
use core.fmt.{Display, display, format};
use core.strconv.format_i32;
use core.result.{Result, is_err};

class Label: Display {
    id: i32
    new(id: i32) { self.id = id; }
    pub fn display(self): str { return "item-" + format_i32(self.id); }
}

fn main(): i32 {
    var text = String.new("  café");
    text.append("🌍::next:: ");
    assert(text.starts_with("  ca") && text.ends_with(":: "));
    assert(!text.ends_with("this pattern is longer than the entire input"));
    assert(text.contains("é🌍") && !text.contains("missing"));
    assert(unwrap_or(text.find("🌍"), 0) == 7);
    let clean = text.trim();
    let parts = clean.split("::");
    assert(parts.len() == 3 && parts.at(2).is_empty());
    assert(parts.at(0).equals(String.new("café🌍")));
    assert(parts.at(1).equals(String.new("next")));
    assert(clean.replace("::", "/").equals(String.new("café🌍/next/")));
    assert(contains("abc", "") && is_none(find("", "a")));
    assert(trim(" \t\r\n") == "" && trim("  a b  ") == "a b");
    assert(replace("aaaaa", "aa", "b").equals(String.new("bba")));
    assert(replace("🌍", "", "|").equals(String.new("|🌍|")));
    let chars = split("é🌍", "");
    assert(chars.len() == 4 && chars.at(0).is_empty() && chars.at(3).is_empty());
    assert(chars.at(1).equals(String.new("é")) && chars.at(2).equals(String.new("🌍")));

    var args: Array<String> = [];
    assert(is_err(format("}", args)) && is_err(format("{}", args)));
    args.push(String.new(display(Label.new(42))));
    args.push(String.new(format_i32(-17)));
    assert(is_err(format("{}", args)));
    match format("{{{}}} = {} 🌍", args) {
        Result.Ok(line) => { assert(line.equals(String.new("{item-42} = -17 🌍"))); },
        Result.Err(_) => { assert(false); },
    };
    return 0;
}
