extern "C" fn getchar(): i32;

fn leap(year: usize): bool {
    return year % 400 == 0 || (year % 4 == 0 && year % 100 != 0);
}

fn length(year: usize, month: usize): usize {
    if month == 2 { return if leap(year) { 29 } else { 28 }; }
    if month == 4 || month == 6 || month == 9 || month == 11 { return 30; }
    return 31;
}

fn main(): i32 {
    var span: usize = 0;
    unsafe* { span = getchar() as usize; }
    var year: usize = 1900;
    var weekday: usize = 0;
    var workdays: usize = 0;
    while year < 1900 + span {
        var month: usize = 1;
        while month <= 12 {
            var day: usize = 1;
            let days = length(year, month);
            while day <= days {
                if weekday < 5 { workdays += 1; }
                weekday = (weekday + 1) % 7;
                day += 1;
            }
            month += 1;
        }
        year += 1;
    }
    println(workdays);
    return 0;
}
