use core.error.Failure;
use core.result.Result;
use core.string.String;

// Application types can choose their own printable representation.
pub interface Display {
    fn display(self): str;
}

pub fn display<T: Display>(value: T): str { return value.display(); }

// Each {} consumes one argument. Double braces are literal braces.
// Only split the template at ASCII punctuation, never inside a scalar.
pub fn format(template: str, args: Array<String>): Result<String, Failure> {
    var out = String.new("");
    var start: usize = 0;
    var i: usize = 0;
    var index: usize = 0;
    while i < template.len() {
        let c = template.at(i);
        if c != 123 && c != 125 { i += 1; continue; }
        out.append(template.slice(start, i));
        if i + 1 < template.len() && template.at(i + 1) == c {
            out.append(template.slice(i, i + 1));
        } else if c == 123 && i + 1 < template.len() && template.at(i + 1) == 125 {
            if index == args.len() { return Result.Err(Failure.new(2, "missing format argument")); }
            out.append_string(args.at(index));
            index += 1;
        } else {
            return Result.Err(Failure.new(1, "unmatched format brace"));
        }
        i += 2;
        start = i;
    }
    if index != args.len() { return Result.Err(Failure.new(3, "unused format argument")); }
    out.append(template.slice(start, i));
    return Result.Ok(out);
}
