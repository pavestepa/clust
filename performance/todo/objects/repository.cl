use crate.domain.{Todo, TodoRepository};

// IDs increase monotonically. A tombstone keeps the remaining IDs stable.
pub class TodoStore: TodoRepository {
    pub items: Array<Todo>

    new() {
        let items: Array<Todo> = [];
        self.items = items;
    }

    pub fn contains(self, id: usize): bool {
        return id > 0 && id <= self.items.len() && self.items[id - 1].id != 0;
    }

    pub fn insert(var self, item: Todo) {
        assert(item.id == self.items.len() + 1);
        var saved = Todo.new(item.id);
        saved.rename(item.title);
        saved.set_done(item.done);
        self.items.push(saved);
    }

    pub fn load(self, var item: Todo) {
        let saved = self.items[item.id - 1];
        item.rename(saved.title);
        item.set_done(saved.done);
    }

    // Prepare the response before publishing the changed field. A rename
    // never needs a snapshot of the title it replaces.
    pub fn rename(var self, title: Array<u8>, var item: Todo) {
        var saved = self.items[item.id - 1];
        item.rename(title);
        item.set_done(saved.done);
        saved.rename(item.title);
    }

    pub fn set_done(var self, done: bool, var item: Todo) {
        var saved = self.items[item.id - 1];
        item.rename(saved.title);
        item.set_done(done);
        saved.set_done(done);
    }

    pub fn remove(var self, id: usize) {
        self.items[id - 1] = Todo.new(0);
    }
}
