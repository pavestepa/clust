//! Observable reference behavior for the derived C9 ownership controls.
use std::rc::Rc;
use std::sync::mpsc;
use std::thread;

struct Item(i32);

impl Drop for Item {
    fn drop(&mut self) {
        print!("{}", self.0);
        if self.0 == 1 && std::env::args().nth(1).as_deref() == Some("stale-panic") {
            panic!("failed during replacement");
        }
    }
}

fn shared() {
    let a = Rc::new(Item(7));
    let b = Rc::clone(&a);
    let weak = Rc::downgrade(&a);
    assert!(Rc::ptr_eq(&a, &b));
    drop(a);
    assert_eq!(weak.strong_count(), 1);
    print!("{}", b.0);
    drop(b);
    assert!(weak.upgrade().is_none());
    print!("0");
}

fn stale() {
    let mut items = vec![Rc::new(Item(1))];
    let weak = Rc::downgrade(&items[0]);
    items.reserve(200);
    assert!(weak.upgrade().is_some());
    items[0] = Rc::new(Item(2));
    assert!(weak.upgrade().is_none());
    print!("0");
}

fn redirect(link: &mut usize, next: usize) {
    *link = next;
}

fn links() {
    let mut links = vec![0, 0, 0];
    for i in 0..4 {
        redirect(&mut links[0], if i < 3 { 1 } else { 2 });
    }
    let path = links[1];
    print!("{}", links[path]);
}

fn grow(fail: bool) {
    let mut items = Vec::new();
    for i in 0..8 {
        items.push(Item(i));
    }
    items.reserve(64);
    items[2] = Item(8);
    items[0] = Item(9);
    print!("99");
    if !fail {
        return;
    }
    panic!("partial execution");
}

fn partial() {
    let _outer = Item(7);
    let mut items = vec![Item(1), Item(2)];
    let _first = Item(3);
    assert!(items.is_empty(), "failed before commit");
    items.push(Item(4));
}

fn task(cancel: bool, delay: usize, borrowed: bool) {
    let mut data = include_bytes!("../clust/driver.cl")[..32].to_vec();
    let (ready, wait) = mpsc::channel();
    let (resume, permit) = mpsc::channel();
    thread::scope(|s| {
        let handle = s.spawn(|| {
            let own = include_bytes!("../clust/driver.cl")[..32].to_vec();
            let input = if borrowed { &data } else { &own };
            let _guard = Item(7);
            assert_eq!(input[0], b'm');
            print!("1");
            ready.send(()).unwrap();
            let permit: mpsc::Receiver<bool> = permit;
            if permit.recv().unwrap() {
                return 0;
            }
            print!("2");
            i32::from(input[0])
        });
        wait.recv().unwrap();
        for _ in 0..delay {
            thread::yield_now();
        }
        resume.send(cancel).unwrap();
        assert_eq!(handle.join().unwrap(), if cancel { 0 } else { 109 });
    });
    data[0] = 3;
    print!("{}", data[0]);
}

fn main() {
    let arg = std::env::args().nth(1).unwrap();
    match arg.as_str() {
        "shared" => shared(),
        "stale" | "stale-panic" => stale(),
        "links" => links(),
        "grow" => grow(false),
        "panic" => grow(true),
        "partial" => partial(),
        _ => task(
            arg.starts_with("cancel"),
            if arg.ends_with('8') { 8 } else { 0 },
            arg == "borrow",
        ),
    }
}
