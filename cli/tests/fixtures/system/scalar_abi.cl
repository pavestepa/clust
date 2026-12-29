extern "C" fn transform(value: u64): u64;
extern "C" fn sink(value: i32);
pub extern "C" fn adapter(value: u64): u64 {
    unsafe* { return transform(value); }
}
pub extern "C" fn record(value: i32) {
    unsafe* { sink(value); }
}
