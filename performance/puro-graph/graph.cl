// Two outgoing edges. Adjacent vertices share their alternative successor.
extern "C" fn getchar(): i32;

class Vertex {
    pub id: usize;
    pub next: usize;
    pub cost: u64;
    pub parent: usize;
    pub tag: u64;
    pub alternative: usize;
    pub revision: u64;
    pub checksum: u64;
    new(index: usize) {
        id = index;
        next = (index * 1664525 + 1013904223) % 262147;
        cost = (index as u64) * 7 + 11;
        parent = index / 2;
        tag = cost ^ 117;
        alternative = (parent * 22695477 + 1) % 262147;
        revision = cost + 1;
        checksum = tag + revision;
    }
}

fn lookup(v: Vertex): Vertex { return v; }
fn charge(v: Vertex): u64 { return v.cost; }
fn score(v: Vertex): u64 { return charge(lookup(v)); }
fn follow(v: Vertex, phase: usize): usize {
    if phase == 0 { return v.alternative; }
    return v.next;
}

fn main(): i32 {
    var start: usize = 0;
    unsafe* { start = (getchar() as u8) as usize; }
    var graph: Array<Vertex> = [];
    var i: usize = 0;
    while i < 262147 {
        graph.push(Vertex.new(i));
        i += 1;
    }
    graph.set(start, Vertex.new(257));
    var total: u64 = 0;
    var index = start;
    i = 0;
    while i < 1048576 {
        let v = graph.at(index);
        total += score(v);
        index = follow(v, i % 4);
        i += 1;
    }
    println(total);
    println(index);
    return 0;
}
