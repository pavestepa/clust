struct Streams {
    pub source: Array<u8>;
    pub history: Array<u8>;
    new() {
        let a: Array<u8> = [];
        let b: Array<u8> = [];
        self.source = a;
        self.history = b;
    }
}

fn count(input: Array<u8>): usize {
    return input.len();
}

fn remember(var output: Array<u8>, value: u8) {
    output.push(value);
}

fn forward(var output: Array<u8>, value: u8) {
    remember(output, value);
}

fn summarize(input: Array<u8>): u64 {
    var scratch: Array<u8> = [];
    var i: usize = 0;
    var total: u64 = 0;
    while i < input.len() {
        forward(scratch, 7);
        total += input.at(i) as u64;
        i += 1;
    }
    return total + (scratch.len() as u64);
}

fn fields(var streams: Streams): u64 {
    var total: u64 = 0;
    var i: usize = 0;
    while i < streams.source.len() {
        forward(streams.history, 5);
        total += streams.source.at(i) as u64;
        i += 1;
    }
    return total;
}

fn inspect(streams: Streams): u64 {
    var total: u64 = 0;
    var i: usize = 0;
    while i < streams.source.len() {
        total += count(streams.history) as u64;
        total += streams.source.at(i) as u64;
        i += 1;
    }
    return total;
}

pub extern "C" fn effect_study(data: Array<u8>): u64 {
    var streams = Streams.new();
    var i: usize = 0;
    while i < data.len() { streams.source.push(data.at(i)); i += 1; }
    let a = summarize(data);
    let b = fields(streams);
    return a + b + inspect(streams);
}
