// A retained input and a later independent allocation.
extern "C" fn snapshot(): i32;

fn consume(values: Array<usize>) {
    assert(values.len()==128 && values[127]==127);
}

fn stage() {
    unsafe* { snapshot(); }
    var scratch: Array<usize> = [];
    while scratch.len()<256 {
        let n = scratch.len();
        scratch.push(n);
    }
    assert(scratch[10]==10);
    assert(scratch.len()==256);
    assert(scratch[255]==255);
    unsafe* { snapshot(); }
}

fn main(): i32 {
    var values: Array<usize> = [];
    while values.len()<128 {
        let n = values.len();
        values.push(n);
    }
    consume(values);
    stage();
    return 0;
}
