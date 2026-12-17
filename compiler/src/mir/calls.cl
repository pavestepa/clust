// Compressed adjacency lists keep edge order and duplicate targets. Every
// callee is validated before its index is used to construct the transpose.
pub class Edges {
    pub starts: Array<usize>;
    pub targets: Array<usize>;
    new() {
        let starts: Array<usize> = [0];
        let targets: Array<usize> = [];
        self.starts = starts;
        self.targets = targets;
    }

    pub fn len(self): usize { return self.starts.len()-1; }

    pub fn add(var self, target: usize) { self.targets.push(target); }

    pub fn finish(var self) {
        let end = self.targets.len();
        self.starts.push(end);
    }

    pub fn valid(self): bool {
        if self.starts.len()==0 || self.starts[0]!=0 { return false; }
        let n = self.len();
        if self.starts[n]!=self.targets.len() { return false; }
        var i: usize = 0;
        while i<n {
            if self.starts[i]>self.starts[i+1] { return false; }
            i += 1;
        }
        i = 0;
        while i<self.targets.len() {
            if self.targets[i]>=n { return false; }
            i += 1;
        }
        return true;
    }

    pub fn reverse(self): Edges {
        assert(self.valid());
        var result = Edges.new();
        var i: usize = 0;
        while i<self.len() { result.starts.push(0); i += 1; }
        i = 0;
        while i<self.targets.len() {
            let slot = self.targets[i]+1;
            let count = result.starts[slot]+1;
            result.starts[slot] = count;
            result.targets.push(0);
            i += 1;
        }
        i = 1;
        while i<result.starts.len() {
            let end = result.starts[i]+result.starts[i-1];
            result.starts[i] = end;
            i += 1;
        }
        var next = result.starts.copy();
        i = 0;
        while i<self.len() {
            var j = self.starts[i];
            while j<self.starts[i+1] {
                let target = self.targets[j];
                let pos = next[target];
                result.targets[pos] = i;
                next[target] = pos+1;
                j += 1;
            }
            i += 1;
        }
        return result;
    }

    // Invoke on the transpose to propagate a may-effect to all callers.
    pub fn propagate(self, var facts: Array<bool>) {
        assert(facts.len()==self.len());
        var work: Array<usize> = [];
        var i: usize = 0;
        while i<facts.len() {
            if facts[i] { work.push(i); }
            i += 1;
        }
        while work.len()>0 {
            let id = work[work.len()-1];
            work.pop();
            i = self.starts[id];
            while i<self.starts[id+1] {
                let caller = self.targets[i];
                if !facts[caller] {
                    facts[caller] = true;
                    work.push(caller);
                }
                i += 1;
            }
        }
    }

    // Iterative DFS. A separate position stack prevents re-scanning outgoing
    // edges when a child returns, even on a deep or very dense graph.
    pub fn finish_order(self): Array<usize> {
        var order: Array<usize> = [];
        var seen: Array<bool> = [];
        var stack: Array<usize> = [];
        var positions: Array<usize> = [];
        while seen.len()<self.len() { seen.push(false); }
        var start: usize = 0;
        while start<self.len() {
            if !seen[start] {
                seen[start] = true;
                stack.push(start);
                positions.push(self.starts[start]);
            }
            while stack.len()>0 {
                let top = stack.len()-1;
                let id = stack[top];
                let pos = positions[top];
                if pos<self.starts[id+1] {
                    let child = self.targets[pos];
                    positions[top] = pos+1;
                    if !seen[child] {
                        seen[child] = true;
                        stack.push(child);
                        positions.push(self.starts[child]);
                    }
                } else {
                    order.push(id);
                    stack.pop();
                    positions.pop();
                }
            }
            start += 1;
        }
        return order;
    }
}

// One sweep owns a component at a time. Clients compute a batch against
// immutable old facts and then publish all changes together. Changes only
// requeue callers in the current component. Discard all facts on failure.
pub class Sweep {
    pub callers: Edges;
    pub work: Array<usize>;
    pub root: usize;
    pub cyclic: bool;
    groups: Array<usize>;
    queued: Array<bool>;
    order: Array<usize>;
    new(edges: Edges) {
        let callers = edges.reverse();
        self.order = callers.finish_order();
        self.callers = callers;
        let work: Array<usize> = [];
        var queued: Array<bool> = [];
        var groups: Array<usize> = [];
        while groups.len()<edges.len() {
            groups.push(edges.len());
            queued.push(false);
        }
        self.work = work;
        self.queued = queued;
        self.groups = groups;
        self.root = edges.len();
        self.cyclic = false;
    }

    pub fn component(var self, edges: Edges): bool {
        assert(self.work.len()==0);
        let n = edges.len();
        while self.order.len()>0 {
            let root = self.order[self.order.len()-1];
            self.order.pop();
            if self.groups[root]!=n { continue; }
            self.root = root;
            self.groups[root] = root;
            self.work.push(root);
            self.cyclic = false;
            var i: usize = 0;
            while i<self.work.len() {
                let id = self.work[i];
                var j = edges.starts[id];
                while j<edges.starts[id+1] {
                    let child = edges.targets[j];
                    if child==root { self.cyclic = true; }
                    if self.groups[child]==n {
                        self.groups[child] = root;
                        self.work.push(child);
                    }
                    j += 1;
                }
                i += 1;
            }
            return true;
        }
        return false;
    }

    pub fn end_round(var self, changed: Array<usize>) {
        var i: usize = 0;
        while i<self.work.len() {
            let id = self.work[i];
            self.queued[id] = false;
            i += 1;
        }
        self.work.clear();
        if !self.cyclic { return; }
        i = 0;
        while i<changed.len() {
            let id = changed[i];
            var j = self.callers.starts[id];
            while j<self.callers.starts[id+1] {
                let caller = self.callers.targets[j];
                if self.groups[caller]==self.root && !self.queued[caller] {
                    self.queued[caller] = true;
                    self.work.push(caller);
                }
                j += 1;
            }
            i += 1;
        }
    }
}
