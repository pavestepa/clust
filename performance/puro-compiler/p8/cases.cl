class Row {
    pub data: Array<usize>
    new() {
        let empty: Array<usize> = [];
        self.data = empty;
    }
}

fn collect(src: Array<usize>): Row {
    var row = Row.new();
    var i: usize = 0;
    while i<src.len() {
        row.data.push(src[i]);
        i+=1;
    }
    return row;
}

fn count(src: Array<usize>): usize {
    var i: usize = 0;
    var total: usize = 0;
    while i<6 {
        var temp = src.copy();
        temp[0] = i;
        total += temp[0];
        i += 1;
    }
    return total;
}

fn main(): i32 {
    let a: Array<usize> = [2,3,4,5,6,7];
    let b = collect(a);
    assert(b.data.len()==6 && b.data[4]==6);
    assert(count(a)==15 && a[0]==2);
    return 0;
}
