// The boundary supplies validated titles. Only the codec needs to know
// whether their bytes are JSON string tokens or decoded UTF-8.
pub class Todo {
    pub id: usize
    pub title: Array<u8>
    pub done: bool

    new(id: usize) {
        self.id = id;
        let title: Array<u8> = [];
        self.title = title;
        self.done = false;
    }

    pub fn rename(var self, title: Array<u8>) {
        self.title = title.copy();
    }

    pub fn set_done(var self, done: bool) {
        self.done = done;
    }
}

pub interface TodoRepository {
    fn contains(self, id: usize): bool;
    fn insert(var self, item: Todo);
    fn load(self, var item: Todo);
    fn update(var self, item: Todo);
    fn remove(var self, id: usize);
}

pub enum Action {
    Read,
    Create,
    Rename,
    SetDone(bool),
    Delete,
}

pub enum Outcome {
    Found,
    Created,
    Deleted,
    Missing,
    Duplicate,
}

// The repository owns stored values. The caller owns the response snapshot.
pub class TodoService {
    new() {}

    pub fn execute<R: TodoRepository>(self, var repository: R, action: Action, title: Array<u8>, var item: Todo): Outcome {
        let exists = repository.contains(item.id);
        return match action {
            Action.Create => {
                if exists { return Outcome.Duplicate; }
                item.rename(title);
                item.set_done(false);
                repository.insert(item);
                Outcome.Created
            },
            Action.Read => {
                if !exists { return Outcome.Missing; }
                repository.load(item);
                Outcome.Found
            },
            Action.Delete => {
                if !exists { return Outcome.Missing; }
                repository.remove(item.id);
                Outcome.Deleted
            },
            Action.Rename => {
                if !exists { return Outcome.Missing; }
                repository.load(item);
                item.rename(title);
                repository.update(item);
                Outcome.Found
            },
            Action.SetDone(done) => {
                if !exists { return Outcome.Missing; }
                repository.load(item);
                item.set_done(done);
                repository.update(item);
                Outcome.Found
            },
        };
    }
}
