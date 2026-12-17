// Offline, bounded plan selection over a topologically ordered, verified menu.
// Each row holds the per-phase effect of one transformation in isolation.
extern "C" fn getchar(): i32;

fn read_number(): usize {
    var c: i32 = 0;
    unsafe* { c = getchar(); }
    assert(c>=48 && c<=57);
    var n: usize = 0;
    while c>=48 && c<=57 {
        n = n*10 + ((c-48) as usize);
        assert(n<=1000000000000000);
        unsafe* { c = getchar(); }
    }
    assert(c==32 || c==10);
    return n;
}

class Menu {
    pub width: usize;
    pub cost: Array<usize>;
    pub requires: Array<usize>;
    pub excludes: Array<usize>;
    pub delta: Array<i64>;
    pub base: Array<i64>;

    new(n: usize, width: usize) {
        self.width = width;
        var cost: Array<usize> = [];
        var requires: Array<usize> = [];
        var excludes: Array<usize> = [];
        var delta: Array<i64> = [];
        var base: Array<i64> = [];
        var j: usize = 0;
        while j<width {
            base.push(read_number() as i64);
            j += 1;
        }
        var bit: usize = 1;
        var i: usize = 0;
        while i<n {
            let price = read_number();
            let need = read_number();
            let conflict = read_number();
            assert(price>0 && need<bit && conflict<bit && (need & conflict)==0);
            cost.push(price);
            requires.push(need);
            excludes.push(conflict);
            j = 0;
            while j<width {
                let single = read_number() as i64;
                delta.push(single-base[j]);
                j += 1;
            }
            bit *= 2;
            i += 1;
        }
        self.cost = cost;
        self.requires = requires;
        self.excludes = excludes;
        self.delta = delta;
        self.base = base;
    }
}

class Search {
    pub mask: usize;
    pub peak: i64;
    pub count: usize;
    pub visits: usize;
    pub limited: bool;
    current: Array<i64>;

    new(menu: Menu) {
        var current: Array<i64> = [];
        var peak: i64 = 0;
        var j: usize = 0;
        while j<menu.width {
            let value = menu.base[j]+0;
            current.push(value);
            if value>peak { peak = value; }
            j += 1;
        }
        self.current = current;
        self.mask = 0;
        self.count = 0;
        self.peak = peak;
        self.visits = 0;
        self.limited = false;
    }

    fn shift(var self, menu: Menu, row: usize, sign: i64) {
        var j: usize = 0;
        while j<menu.width {
            let value = self.current[j]+sign*menu.delta[row*menu.width+j];
            self.current[j] = value;
            j += 1;
        }
    }

    // Relax conflicts, dependencies and aggregate cost. Accept every
    // negative remaining delta independently in each phase for a lower bound.
    fn bound(self, menu: Menu, start: usize, left: usize): i64 {
        var peak: i64 = 0;
        var j: usize = 0;
        while j<menu.width {
            var value = self.current[j]+0;
            var i = start+0;
            while i<menu.cost.len() {
                let change = menu.delta[i*menu.width+j];
                if change<0 && menu.cost[i]<=left { value += change; }
                i += 1;
            }
            if value>peak { peak = value; }
            j += 1;
        }
        return peak;
    }

    pub fn visit(var self, menu: Menu, start: usize, mask: usize, count: usize,
                 left: usize, limit: usize) {
        if self.visits>=limit { self.limited = true; return; }
        self.visits += 1;
        var peak: i64 = 0;
        var j: usize = 0;
        while j<menu.width {
            if self.current[j]>peak { peak = self.current[j]+0; }
            j += 1;
        }
        if peak<self.peak || (peak==self.peak &&
            (count<self.count || (count==self.count && mask<self.mask))) {
            self.peak = peak;
            self.mask = mask;
            self.count = count;
        }
        if left==0 { return; }
        let lower = self.bound(menu,start,left);
        if lower>self.peak || (lower==self.peak && count>=self.count) { return; }
        var i = start+0;
        let one: usize = 1;
        while i<menu.cost.len() && !self.limited {
            let price = menu.cost[i]+0;
            if price<=left && (mask & menu.requires[i])==menu.requires[i] &&
               (mask & menu.excludes[i])==0 {
                self.shift(menu,i,1);
                self.visit(menu,i+1,mask | (one << i),count+1,left-price,limit);
                self.shift(menu,i,-1);
            }
            i += 1;
        }
    }
}

fn main(): i32 {
    let cases = read_number();
    var i: usize = 0;
    while i<cases {
        let n = read_number();
        let width = read_number();
        let budget = read_number();
        let limit = read_number();
        assert(n<=32 && width>0 && width<=64 && limit<=100000);
        let menu = Menu.new(n,width);
        var best = Search.new(menu);
        best.visit(menu,0,0,0,budget,limit);
        println(best.mask);
        println(best.peak);
        println(best.visits);
        println(if best.limited {1} else {0});
        i += 1;
    }
    return 0;
}
