pub extern "C" fn nextRead(pending: i32): i32 {
    if pending!=0 { return 0; }
    return 1;
}

pub extern "C" fn canFault(x: i32): i32 {
    return 100 / x;
}

fn indirect(x: i32): i32 { return x; }

pub extern "C" fn callsOut(x: i32): i32 {
    return indirect(x);
}

pub extern "C" fn cycle(x: i32): i32 {
    let y = x;
    while y!=0 { }
    return y;
}

pub extern "C" fn cleanup(x: i32): i32 {
    var data: Array<i32> = [];
    data.push(x);
    return data[0];
}
