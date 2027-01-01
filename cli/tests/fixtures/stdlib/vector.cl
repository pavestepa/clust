use core.option.{is_none, unwrap_or};
use core.cmp.equal_i32;
use core.string.String;
use core.iter.{map, filter, any, all, fold};

fn twice(n: i32): i32 { return n * 2; }
fn sum(a: i32, b: i32): i32 { return a + b; }
fn first_two(n: i32): bool { assert(n < 3); return n == 2; }
fn even(n: i32): bool { return n % 2 == 0; }

class Ticket {
    pub id: i32
    new(id: i32) { self.id = id; }
    drop() { println(self.id); }
}

fn main(): i32 {
    var v = [2, 3];
    v.insert(0, 1);
    v.insert(3, 4);
    assert(any(v, first_two) && !all(v, first_two));
    let doubled = map<i32, i32>(filter(v, even), twice);
    assert(doubled[0] == 4 && doubled[1] == 8);
    assert(fold<i32, i32>(doubled, 1, sum) == 13);
    v.reverse();
    assert(unwrap_or(v.remove(1), 0) == 3);
    let more: Array<i32> = [5, 6];
    v.extend(more);
    v.retain(even);
    assert(v.contains(4, equal_i32) && !v.contains(7, equal_i32));
    assert(v.len() == 3 && v[0] == 4 && v[1] == 2 && v[2] == 6);
    assert(is_none(v.remove(3)));
    v.swap(0, 0);
    v.clear();
    v.reverse();
    assert(all(v, even) && !any(v, even));
    assert(v.is_empty() && is_none(v.remove(0)));
    var empty = [];
    empty.insert(0, 99);
    assert(empty[0] == 99);
    var source: Array<String> = [];
    var copy: Array<String> = [];
    var text = String.new("a");
    text.append("bc");
    source.push(text);
    copy.extend(source);
    source.clear();
    assert(copy[0].equals(String.new("abc")));

    var tickets: Array<Ticket> = [];
    tickets.insert(0, Ticket.new(2));
    tickets.insert(0, Ticket.new(1));
    tickets.insert(2, Ticket.new(3));
    tickets.reverse();
    assert(tickets[0].id == 3 && tickets[2].id == 1);
    tickets.remove(1);
    tickets.clear();
    return 0;
}
