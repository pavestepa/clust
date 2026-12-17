// Mode zero is unresolved. Preserve the first site even when union by rank
// chooses the other root. Failed unifications leave both sets unchanged.
pub const OWNED: u8 = 1;
pub const VIEW: u8 = 2;
[Copy] pub struct Conflict {
    pub code: u8;
    pub first: u32;
    pub second: u32;
    new(code: u8, first: u32, second: u32) {
        self.code = code;
        self.first = first;
        self.second = second;
    }
}

pub class Modes {
    parents: Array<usize>;
    ranks: Array<usize>;
    modes: Array<u8>;
    sites: Array<u32>;
    new() {
        let parents: Array<usize> = [];
        let ranks: Array<usize> = [];
        let modes: Array<u8> = [];
        let sites: Array<u32> = [];
        self.parents = parents;
        self.ranks = ranks;
        self.modes = modes;
        self.sites = sites;
    }
    pub variable(var self): usize {
        let next = self.parents.len();
        self.parents.push(next);
        self.ranks.push(0);
        self.modes.push(0);
        self.sites.push(0);
        return next;
    }
    fn root(self, index: usize): usize {
        var current = index;
        while current < self.parents.len() && self.parents[current] != current { current = self.parents[current]; }
        return current;
    }
    pub constrain(var self, index: usize, mode: u8, location: u32): Conflict {
        let root = self.root(index);
        if root >= self.parents.len() { return Conflict.new(1,0,0); }
        if self.modes[root] == 0 {
            self.modes.set(root,mode);
            self.sites.set(root,location);
        } else if self.modes[root] != mode { return Conflict.new(2,self.sites[root],location); }
        return Conflict.new(0,0,0);
    }
    pub unify(var self, left: usize, right: usize): Conflict {
        let a = self.root(left);
        let b = self.root(right);
        if a >= self.parents.len() || b >= self.parents.len() { return Conflict.new(1,0,0); }
        if a == b { return Conflict.new(0,0,0); }
        if self.modes[a] != 0 && self.modes[b] != 0 && self.modes[a] != self.modes[b] {
            return Conflict.new(2,self.sites[a],self.sites[b]);
        }
        let source = if self.modes[a] != 0 { a } else { b };
        let mode = self.modes[source];
        let location = self.sites[source];
        let parent = if self.ranks[a] < self.ranks[b] { b } else { a };
        let child = if parent == a { b } else { a };
        if self.ranks[a] == self.ranks[b] {
            let rank = self.ranks[a]+1;
            self.ranks.set(parent,rank);
        }
        self.parents.set(child,parent);
        self.modes.set(parent,mode);
        self.sites.set(parent,location);
        return Conflict.new(0,0,0);
    }
    pub requirement(self, index: usize): u8 {
        let id = self.root(index);
        if id >= self.parents.len() { return 255; }
        return self.modes[id];
    }
    pub finish(self): Array<u8> {
        var result: Array<u8> = [];
        var i: usize = 0;
        while i < self.parents.len() {
            let mode = self.requirement(i);
            result.push(if mode == 0 { OWNED } else { mode });
            i += 1;
        }
        return result;
    }
}
