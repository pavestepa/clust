use core.result.Result;
use core.string.String;

// One output per (zone, instant) pair in input order. Include pre-epoch
// timestamps and dates beyond the explicit 32-bit transition table.
fn main(): i32 {
    let source = match core.fs.read_text(String.new("zones.csv")) {
        Result.Ok(value) => value,
        Result.Err(_) => { return 1; },
    };
    let names = match core.csv.parse(source, 44) {
        Result.Ok(rows) => rows,
        Result.Err(_) => { return 2; },
    };
    let instants: Array<i64> = [
        -2208988800, -1, 0, 946684800, 1710115200, 1721001600,
        2524608000, 2540246400, 4102444800
    ];
    var i: usize = 0;
    while i < names.len() {
        let name = names.at(i).field(0);
        let zone = match core.calendar.load_zone(name) {
            Result.Ok(value) => value,
            Result.Err(_) => { core.io.stderr().write_text(name); return 3; },
        };
        var j: usize = 0;
        while j < instants.len() {
            let time = instants.at(j) + 0;
            match zone.at(time, 0) {
                Result.Ok(d) => { println(time); println(d.offset); },
                Result.Err(_) => { core.io.stderr().write_text(name); return 4; },
            };
            j += 1;
        }
        i += 1;
    }
    return 0;
}
