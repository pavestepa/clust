#[link("c")]
extern "C" fn abs(value: i32): i32;

fn main(): i32 {
    unsafe* { return abs(-7); }
}
