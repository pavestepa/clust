class Todo {
    pub title: string
    pub done: bool

    new(title: string) {
        self.title = title;
        self.done = false;
    }

    pub fn finish(var self) {
        self.done = true;
    }
}

class Drafts {
    pub first: Todo
    pub second: Todo
    new(first: Todo, second: Todo) { self.first = first; self.second = second; }
}

fn finish_draft(var draft: Todo): async {
    yield_now();
    draft.finish();
}

fn finish_both(): async {
    var drafts = Drafts.new(Todo.new("Outline"), Todo.new("Summary"));
    var notes = Todo.new("Notes");
    let first = spawn(finish_draft(drafts.first));
    let second = spawn(finish_draft(drafts.second));

    notes.finish();
    first.join();
    assert(drafts.first.done);
    second.join();
    assert(drafts.second.done && notes.done);
}

fn main(): async i32 {
    finish_both();
    return 0;
}
