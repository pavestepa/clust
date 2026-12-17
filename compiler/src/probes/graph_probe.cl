mod calls;
mod transport;
use crate.calls.{Edges,Sweep};
use crate.transport.{read_input,number,byte};

fn solve(edges: Edges, kind: u8, budget: usize) {
    var sweep = Sweep.new(edges);
    var values: Array<usize> = [];
    var effects: Array<bool> = [];
    var changed: Array<usize> = [];
    var updates: Array<usize> = [];
    while values.len()<edges.len() {
        values.push(0);
        effects.push(values.len()==edges.len());
    }
    sweep.callers.propagate(effects);
    var visits: usize = 0;
    while sweep.component(edges) {
        var round: usize = 0;
        while sweep.work.len()>0 {
            if sweep.cyclic && round>=budget {
                byte(1);
                number(sweep.root);
                number(visits);
                return;
            }
            changed.clear();
            updates.clear();
            var i: usize = 0;
            while i<sweep.work.len() {
                let id = sweep.work[i];
                visits += 1;
                var next: usize = 1;
                if kind==0 {
                    next = next << (id % 64);
                    var j = edges.starts[id];
                    while j<edges.starts[id+1] {
                        next = next | values[edges.targets[j]];
                        j += 1;
                    }
                } else if kind==1 {
                    if id+1<edges.len() { next += values[id+1]; }
                } else { next = 1-values[id]; }
                if next!=values[id] {
                    changed.push(id);
                    updates.push(next);
                }
                i += 1;
            }
            i = 0;
            while i<changed.len() {
                values[changed[i]] = updates[i];
                i += 1;
            }
            sweep.end_round(changed);
            round += 1;
        }
    }
    byte(0);
    number(visits);
    var i: usize = 0;
    while i<edges.len() {
        number(values[i]);
        byte(if effects[i] {1} else {0});
        i += 1;
    }
}

fn word(input: Array<u8>, i: usize): usize {
    return (input[i] as usize) | ((input[i+1] as usize) << 8);
}

fn main() {
    let input = read_input();
    var pos: usize = 0;
    while pos<input.len() {
        let kind = input[pos];
        let budget = input[pos+1] as usize;
        let n = word(input,pos+2);
        pos += 4;
        var edges = Edges.new();
        var i: usize = 0;
        while i<n {
            let count = word(input,pos);
            pos += 2;
            var j: usize = 0;
            while j<count {
                edges.add(word(input,pos));
                pos += 2;
                j += 1;
            }
            edges.finish();
            i += 1;
        }
        if edges.valid() { solve(edges,kind,budget); }
        else { byte(2); }
    }
}
