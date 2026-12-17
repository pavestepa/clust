unsafe extern "C" {
    fn getchar() -> i32;
}

fn evaluate() -> i32 {
    let mut stack = Vec::<i32>::new();
    loop {
        // SAFETY: getchar has no pointer arguments.
        let c = unsafe { getchar() };
        match c {
            -1 => break,
            48..=57 => stack.push(c - 48),
            43 | 45 | 42 if stack.len() >= 2 => {
                let b = stack.pop().unwrap();
                let a = stack.pop().unwrap();
                stack.push(match c {
                    43 => a + b,
                    45 => a - b,
                    _ => a * b,
                });
            }
            _ => return -1,
        }
    }
    if stack.len() == 1 {
        stack[0]
    } else {
        -1
    }
}

fn main() {
    println!("{}", evaluate());
}
