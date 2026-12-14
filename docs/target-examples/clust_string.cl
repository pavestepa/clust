fn greet(name: string): string {
    return "Hello, " + name;
}

fn main(): i32 {
    let message = greet("🌍");
    println(message);
    assert(message.len() == 11);
    assert(message.slice(7, 11) == "🌍");
    assert(message == "Hello, 🌍");
    return 0;
}
