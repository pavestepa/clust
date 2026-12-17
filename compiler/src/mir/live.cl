// Backward liveness on a pruned control-flow graph. A destination is
// overwritten only on success. Its old value can still be read on unwind.
use crate.flow.{Block,Builder};
use crate.calls.Edges;
use crate.hir.Node;

fn mask(id: usize): u64 {
    let one: u64 = 1;
    return one << (id % 64);
}

fn insert(var bits: Array<u64>, slot: usize) {
    let word = slot/64;
    let value = bits[word] | mask(slot);
    bits[word] = value;
}

fn remove(var bits: Array<u64>, slot: usize) {
    let word = slot/64;
    let value = bits[word] & !mask(slot);
    bits[word] = value;
}

fn read(arg: Node, var bits: Array<u64>) {
    if arg.kind!=1 && arg.kind!=2 { return; }
    insert(bits,arg.slot);
    var i: usize = 0;
    while i<arg.children.len() {
        if arg.children[i].kind==4 { insert(bits,arg.children[i].slot); }
        i += 1;
    }
}

fn uses(block: Block, var bits: Array<u64>) {
    if block.kind!=7 || block.target.children.len()!=0 { read(block.target,bits); }
    var i: usize = 0;
    while i<block.args.len() {
        read(block.args[i],bits);
        i += 1;
    }
}

pub class Liveness {
    pub words: usize;
    pub incoming: Array<u64>;
    pub outgoing: Array<u64>;
    new() {
        self.words = 0;
        let incoming: Array<u64> = [];
        let outgoing: Array<u64> = [];
        self.incoming = incoming;
        self.outgoing = outgoing;
    }

    pub fn active(self, block: usize, local: usize): bool {
        return (self.incoming[block*self.words+local/64] & mask(local))!=0;
    }

    pub fn retained(self, block: Block, word: usize): u64 {
        assert(block.kind==7 && word<self.words);
        var normal = self.incoming[block.next*self.words+word];
        if block.target.children.len()==0 && block.target.slot/64==word {
            normal = normal & !mask(block.target.slot);
        }
        return normal | self.incoming[block.other*self.words+word];
    }

    // Both provisional graphs and COLI use the destructor observations
    // of their own physical layouts, independently of explicit reads.
    pub fn analyze(var self, body: Builder, drop_reads: Array<bool>) {
        assert(drop_reads.len()==body.locals.len());
        self.words = (body.locals.len()+63)/64;
        let count = body.blocks.len();
        let size = count*self.words;
        self.incoming.clear();
        self.outgoing.clear();
        self.incoming.reserve(size);
        self.outgoing.reserve(size);
        while self.incoming.len()<size {
            self.incoming.push(0);
            self.outgoing.push(0);
        }
        var edges = Edges.new();
        var work: Array<usize> = [];
        var queued: Array<bool> = [];
        var bits: Array<u64> = [];
        while bits.len()<self.words { bits.push(0); }
        var i: usize = 0;
        while i<count {
            let block = body.blocks[i];
            if block.kind>=3 { edges.add(block.next); }
            if block.kind==4 || block.kind>=6 { edges.add(block.other); }
            edges.finish();
            work.push(count-1-i);
            queued.push(true);
            i += 1;
        }
        let readers = edges.reverse();
        i = 0;
        while i<work.len() {
            let id = work[i];
            queued[id] = false;
            let block = body.blocks[id];
            let start = id*self.words;
            var word: usize = 0;
            while word<self.words {
                var value: u64 = 0;
                if block.kind>=3 { value = self.incoming[block.next*self.words+word]; }
                if block.kind==4 || block.kind>=6 { value = value | self.incoming[block.other*self.words+word]; }
                self.outgoing[start+word] = value;
                bits[word] = value;
                word += 1;
            }
            if block.kind==7 && block.target.children.len()==0 {
                let slot = block.target.slot;
                if drop_reads[slot] { insert(bits,slot); }
                else if (self.incoming[block.other*self.words+slot/64] & mask(slot))==0 { remove(bits,slot); }
            } else if block.kind==5 {
                var j: usize = 0;
                while j<block.ends.len() {
                    let slot = block.ends[j];
                    if drop_reads[slot] { insert(bits,slot); }
                    else { remove(bits,slot); }
                    j += 1;
                }
            }
            uses(block,bits);
            var changed = false;
            word = 0;
            while word<self.words {
                if bits[word]!=self.incoming[start+word] {
                    changed = true;
                    self.incoming[start+word] = bits[word];
                }
                word += 1;
            }
            if changed {
                var j = readers.starts[id];
                while j<readers.starts[id+1] {
                    let prior = readers.targets[j];
                    if !queued[prior] {
                        queued[prior] = true;
                        work.push(prior);
                    }
                    j += 1;
                }
            }
            i += 1;
        }
    }
}
