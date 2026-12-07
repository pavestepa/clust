#[link("c")]
#[safety("The destination must remain writable for count bytes; the call retains no pointer.")]
extern "C" fn memset(destination: var *u8, value: i32, count: usize): var *u8;

fn main(): i32 {
    var value: u8 = 0;
    unsafe* {
        let address = memset(&var value, 7, 1);
        assert(address.* == 7);
    }
    return value as i32;
}
