struct Node {
    value: i32,
}

impl Node {
    fn read(&self) -> i32 {
        self.value
    }
}

fn main() {
    let mut total = 0i64;
    for value in 0..20_000_000 {
        let node = Node { value };
        total += node.read() as i64;
    }
    std::process::exit((total % 251) as i32);
}
