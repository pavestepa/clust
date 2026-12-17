// The generated coefficient function and P13 Search class complete this file.
extern "C" fn getchar(): i32;

class Menu {
    pub width: usize;
    pub cost: Array<usize>;
    pub requires: Array<usize>;
    pub excludes: Array<usize>;
    pub delta: Array<i64>;
    pub base: Array<i64>;

    new(base: Array<i64>, changes: Array<i64>) {
        self.width = 5;
        var prices: Array<usize> = [];
        var needs: Array<usize> = [];
        var conflicts: Array<usize> = [];
        while prices.len() < 3 {
            prices.push(1);
            needs.push(0);
            conflicts.push(0);
        }
        self.cost = prices;
        self.requires = needs;
        self.excludes = conflicts;
        self.delta = changes;
        self.base = base;
    }
}

// Cheap source hint, independent of paths and program names. A misclassification
// changes the ranking only. The compiler still checks every transformation.
fn has_array(): bool {
    let pattern = "Array<";
    var matched: usize = 0;
    while true {
        var next: i32 = 0;
        unsafe* { next = getchar(); }
        if next < 0 { return false; }
        if (next as u8) == pattern[matched] {
            matched += 1;
            if matched == pattern.len() { return true; }
        } else {
            matched = if next == 65 { 1 } else { 0 };
        }
    }
    return false;
}

fn main(): i32 {
    let arrays = has_array();
    let menu = coefficients(arrays);
    var best = Search.new(menu);
    best.visit(menu, 0, 0, 0, 2, 6);
    println(best.mask);
    return 0;
}
