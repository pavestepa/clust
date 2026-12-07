fn main(): i32 {
    var value = 3;
    unsafe* {
        let out: var *i32 = &var value;
        out.* = 7;
        let view: *i32 = &value;
        let nested: **i32 = &view;
        return nested.*.*;
    }
}
