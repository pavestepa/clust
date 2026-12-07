// The provider owns the opaque allocation until device_close consumes it.
#[link("device")]
extern "C" {
    fn device_make(): var *u8;
    fn device_append(handle: var *u8): ();
    fn device_size(handle: *u8): usize;
    fn device_close(handle: var *u8): ();
    fn device_released(): usize;
}

fn main(): i32 {
    unsafe* {
        let handle = device_make();
        if (handle as usize) == 0 { return 1; }
        device_append(handle);
        let size = device_size(handle as *u8);
        device_close(handle);
        return (size + device_released()) as i32;
    }
}
