fn add(total: i32, value: i32): i32 {
    return total + value;
}

fn snapshot(total: Mutex<i32>): async i32 {
    return total.read();
}

fn produce(output: Sender<i32>, total: Mutex<i32>): async {
    total.update(4, add);
    output.send(7).is_ok();
}

fn main(): async i32 {
    let (output, input) = channel(1);
    var inbox = input;
    let total = mutex(0);
    // The task and main both use `total`; COLI infers the shared owner.
    let worker = spawn(produce(output, total));
    let counter = actor(1, 2, add);
    let mailbox = counter.sender();
    mailbox.send(inbox.recv().unwrap_or(0)).is_ok();
    worker.join();
    // Closing is a semantic operation of the channel, not memory management.
    mailbox.close();
    let value = snapshot(total);
    return counter.finish() + value;
}
