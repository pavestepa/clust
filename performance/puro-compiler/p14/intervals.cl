extern "C" fn getchar(): i32;

class Window {
    pub start: usize;
    pub end: usize;
    new(index: usize, seed: usize) {
        start = index * 6 + (seed + index) % 4;
        end = start + (index * 7 + seed) % 17 + 1;
    }
}

fn lookup(windows: Array<Window>, index: usize): Window {
    return windows.at(index);
}

fn covered(windows: Array<Window>): usize {
    var last: usize = 0;
    var total: usize = 0;
    var i: usize = 0;
    while i < windows.len() {
        let w = lookup(windows, i);
        if w.end > last {
            let first = if w.start > last { w.start } else { last };
            total += w.end - first;
            last = w.end;
        }
        i += 1;
    }
    return total;
}

fn main(): i32 {
    var seed: usize = 0;
    unsafe* { seed = getchar() as usize; }
    var windows: Array<Window> = [];
    var i: usize = 0;
    while i < seed * 101 {
        windows.push(Window.new(i, seed));
        i += 1;
    }
    println(covered(windows));
    return 0;
}
