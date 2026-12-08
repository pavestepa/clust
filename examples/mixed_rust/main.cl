#[link("device")]
extern "C" fn device_run(): i32;

fn main(): i32 {
    unsafe* { return device_run(); }
}
