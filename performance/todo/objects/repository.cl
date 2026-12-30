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
        saved.setDone(item.done);
        self.items.push(saved);
    }

    pub fn load(self, var item: Todo) {
        let saved = self.items[item.id - 1];
        item.rename(saved.title);
        item.setDone(saved.done);
    }

    pub fn update(var self, item: Todo) {
        var saved = self.items.at_mut(item.id - 1);
        saved.rename(item.title);
        saved.setDone(item.done);
    }

    pub fn remove(var self, id: usize) {
        self.items[id - 1] = Todo.new(0);
    }
}
