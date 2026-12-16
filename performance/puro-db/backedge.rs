use std::io::{self, Read};

#[cfg(not(borrow))]
fn visit(value: u64) -> u64 {
    use std::rc::{Rc, Weak};
    struct Parent {
        value: u64,
        child: Child,
    }
    struct Child {
        parent: Weak<Parent>,
    }
    let parent = Rc::new_cyclic(|p| Parent {
        value,
        child: Child { parent: p.clone() },
    });
    parent.child.parent.upgrade().map_or(0, |p| p.value)
}

#[cfg(borrow)]
fn visit(value: u64) -> u64 {
    use std::cell::Cell;
    struct Parent<'a> {
        value: u64,
        child: Cell<Option<Child<'a>>>,
    }
    #[derive(Clone, Copy)]
    struct Child<'a> {
        parent: &'a Parent<'a>,
    }
    let p = Parent {
        value,
        child: Cell::new(None),
    };
    p.child.set(Some(Child { parent: &p }));
    p.child.get().map_or(0, |child| child.parent.value)
}

fn main() {
    let mut byte = [0];
    io::stdin().read_exact(&mut byte).unwrap();
    let mut x = u64::from(byte[0]);
    let mut total = 0u64;
    for _ in 0..300001 {
        x = (x * 1664525 + 1013904223) % 4294967296;
        total += visit(x);
    }
    println!("{total}");
}
