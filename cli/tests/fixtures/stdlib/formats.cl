use core.result.{Result, is_err, is_ok};
use core.string.String;
use core.utf8.encode;
use core.xml.{Event, START, END, TEXT};

fn checked(value: Result<String, i32>): String {
    return match value {
        Result.Ok(s) => s.clone(),
        Result.Err(_) => { assert(false); return String.new(""); },
    };
}

fn patterns(): i32 {
    assert(is_err(core.regex.compile(String.new("[broken"))));
    let expression = match core.regex.compile_case(String.new("([a-z]+)-([0-9]+)(!)?"), true) {
        Result.Ok(value) => value,
        Result.Err(_) => { return 1; },
    };
    let input = String.new("Abc-123 def-5!");
    let hits = match expression.find_all(input) {
        Result.Ok(items) => items,
        Result.Err(_) => { return 2; },
    };
    assert(hits.len() == 2 && hits.at(0).start == 0 && hits.at(0).end == 7);
    assert(is_err(hits.at(0).group(3)));
    assert(checked(hits.at(1).group(1)).equals(String.new("def")));
    let out = checked(expression.replace_all(input, String.new("$$$2=$1$3")));
    assert(out.equals(String.new("$123=Abc $5=def!")));
    let anchor = match core.regex.compile(String.new("^abc")) {
        Result.Ok(value) => value,
        Result.Err(_) => { return 3; },
    };
    assert(anchor.matches(String.new("abc123")));
    assert(is_err(anchor.find(String.new("aabc"), 1)));
    let zero = match core.regex.compile(String.new("z*")) {
        Result.Ok(value) => value,
        Result.Err(_) => { return 4; },
    };
    assert(checked(zero.replace_all(String.new("ab"), String.new("."))).equals(String.new(".a.b.")));
    let dot = match core.regex.compile(String.new(".")) {
        Result.Ok(value) => value,
        Result.Err(_) => { return 5; },
    };
    let scalar: Array<u8> = [240, 159, 152, 128];
    let input = checked(core.utf8.decode(scalar));
    assert(is_err(dot.find(input, 1)));
    assert(checked(dot.replace_all(input, String.new("x"))).equals(String.new("x")));
    return 0;
}

fn records(): i32 {
    let source = String.new("a;\"has;separator\";\"line\r\nbreak\"\r\nb;\"say \"\"hi\"\"\";\r\n");
    let rows = match core.csv.parse(source, 59) {
        Result.Ok(data) => data,
        Result.Err(_) => { return 1; },
    };
    assert(rows.len() == 2 && rows.at(0).len() == 3);
    assert(rows.at(0).field(2).equals(String.new("line\r\nbreak")));
    assert(rows.at(1).field(1).equals(String.new("say \"hi\"")));
    assert(rows.at(1).field(2).is_empty());
    assert(checked(core.csv.format(rows, 59)).equals(source));
    var r = core.csv.Reader.new(encode(String.new("a,b\nc,\"bad")), 44);
    assert(is_ok(r.next()) && r.offset() == 4);
    assert(is_err(r.next()) && r.offset() == 4);
    assert(is_err(core.csv.parse(String.new("a,\"bad\"x"), 44)));
    assert(is_err(core.csv.parse(String.new("a,b\"x"), 44)));
    assert(is_err(core.csv.parse(source, 10)));
    let bad: Array<u8> = [255];
    var broken = core.csv.Reader.new(bad, 44);
    assert(is_err(broken.next()));
    return 0;
}

fn markup(): i32 {
    let source = String.new("<?xml version=\"1.0\"?><r a=\"x&amp;y\">text<![CDATA[<]]>&gt;<empty/></r>");
    let entries = match core.xml.parse(source) {
        Result.Ok(v) => v,
        Result.Err(_) => { return 1; },
    };
    assert(entries.len() == 5 && entries.at(0).kind == START && entries.at(4).kind == END);
    assert(checked(entries.at(0).attribute(String.new("a"))).equals(String.new("x&y")));
    assert(entries.at(1).kind == TEXT && entries.at(1).value.equals(String.new("text<>")));
    let out = checked(core.xml.encode(entries));
    assert(out.equals(String.new("<r a=\"x&amp;y\">text&lt;&gt;<empty></empty></r>")));
    var start = Event.new(START, String.new("item"));
    assert(is_ok(start.add(String.new("id"), String.new("\"x\"\n"))));
    assert(is_err(start.add(String.new("id"), String.new("duplicate"))));
    var items: Array<Event> = [];
    items.push(start);
    items.push(Event.new(TEXT, String.new("&")));
    assert(is_err(core.xml.encode(items)));
    items.push(Event.new(END, String.new("item")));
    assert(checked(core.xml.encode(items)).equals(String.new("<item id=\"&quot;x&quot;&#10;\">&amp;</item>")));
    assert(is_err(core.xml.parse(String.new("<a></b>"))));
    assert(is_err(core.xml.parse(String.new("<a/><b/>"))));
    assert(is_err(core.xml.parse(String.new("<!DOCTYPE a><a/>"))));
    assert(is_err(core.xml.parse(String.new("<a>&unknown;</a>"))));
    return 0;
}

fn templates(): i32 {
    let source = String.new("{{! report}}{{#ok}}{{title.name}}: {{#rows}}[{{.}}]{{/rows}}{{/ok}}{{^empty}}!{{/empty}}");
    let t = match core.template.compile(source) {
        Result.Ok(value) => value,
        Result.Err(_) => { return 1; },
    };
    let data = String.new("{\"ok\":true,\"title\":{\"name\":\"<A&B>\"},\"rows\":[1,\"two\"],\"empty\":[]}");
    let doc = match core.json.decode(encode(data)) {
        Result.Ok(value) => value,
        Result.Err(_) => { return 2; },
    };
    assert(checked(t.render(doc, true, 64)).equals(String.new("&lt;A&amp;B&gt;: [1][two]!")));
    assert(checked(t.render(doc, false, 64)).equals(String.new("<A&B>: [1][two]!")));
    assert(is_err(t.render(doc, true, 10)));
    assert(is_err(core.template.compile(String.new("{{#x}}a{{/y}}"))));
    assert(is_err(core.template.compile(String.new("{{#x}}"))));
    assert(is_err(core.template.compile(String.new("{{x"))));
    return 0;
}

fn main(): i32 {
    assert(patterns() == 0);
    assert(records() == 0);
    assert(markup() == 0);
    assert(templates() == 0);
    return 0;
}
