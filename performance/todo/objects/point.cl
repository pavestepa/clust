// Adapter for the P0 host. The owner holds the shard lock from lookup
// through response encoding. No managed reference enters the native table.
class PointRepository: TodoRepository {
    rows: var *()
    key: i32
    pub row: var *Row

    new(rows: var *(), id: i32) {
        self.rows = rows;
        self.key = id;
        unsafe* { self.row = clust_table_get(rows, id) as var *Row; }
    }

    pub fn contains(self, id: usize): bool {
        unsafe* { return id == (self.key as usize) && (self.row as usize) != 0; }
    }

    pub fn insert(var self, item: Todo) {
        unsafe* {
            self.row = calloc(1, size_of<Row>()) as var *Row;
            assert((self.row as usize) != 0);
            (*self.row).id = self.key;
            (*self.row).done = if item.done { 1 } else { 0 };
            self.write_title(item.title);
            let old = clust_table_put(self.rows, self.key, self.row as var *());
            assert((old as usize) == 0);
        }
    }

    pub fn load(self, var item: Todo) {
        unsafe* {
            let row = self.row;
            read_title(&var (*row).title as *u8, (*row).length, item.title);
            item.set_done((*row).done == 1);
        }
    }

    fn write_title(var self, title: Array<u8>) {
        unsafe* {
            let row = self.row;
            let size = title.len();
            assert(size <= 256);
            (*row).length = size;
            let dst = &var (*row).title as var *u8;
            var i: usize = 0;
            while i < size {
                *(dst + i) = title[i];
                i += 1;
            }
        }
    }

    pub fn rename(var self, title: Array<u8>, var item: Todo) {
        item.rename(title);
        unsafe* { item.set_done((*self.row).done == 1); }
        self.write_title(item.title);
    }

    pub fn set_done(var self, done: bool, var item: Todo) {
        unsafe* { read_title(&var (*self.row).title as *u8, (*self.row).length, item.title); }
        item.set_done(done);
        unsafe* { (*self.row).done = if done { 1 } else { 0 }; }
    }

    pub fn remove(var self, id: usize) {
        unsafe* {
            free(clust_table_remove(self.rows, id as i32));
            self.row = (0 as usize) as var *Row;
        }
    }
}

unsafe fn read_title(src: *u8, size: usize, var title: Array<u8>) {
    assert(size <= 256);
    title.clear();
    title.reserve(size);
    var i: usize = 0;
    while i < size {
        unsafe* { title.push(*(src + i)); }
        i += 1;
    }
}

fn action_for(method: i32, kind: i32): Action {
    if method == 1 { return Action.Read; }
    if method == 2 { return Action.Create; }
    if method == 4 { return Action.Delete; }
    if kind == 1 { return Action.Rename; }
    return Action.SetDone(kind == 2);
}

unsafe fn memory(rows: var *(), s: var *Stream, d: var *Decoder): i32 {
    unsafe* {
        let q = &var (*d).query;
        var store = PointRepository.new(rows, (*q).id);
        let service = TodoService.new();
        var item = Todo.new((*q).id as usize);
        let action = action_for((*q).method, (*q).kind);
        var title: Array<u8> = [];
        if (*q).kind == 1 {
            read_title(&var (*q).title as *u8, (*q).length, title);
        }
        let outcome = service.execute(store, action, title, item);
        let nil = (0 as usize) as var *Row;
        return match outcome {
            Outcome.Created => respond(s, d, 201, store.row),
            Outcome.Found => respond(s, d, 200, store.row),
            Outcome.Deleted => respond(s, d, 200, nil),
            Outcome.Missing => respond(s, d, 404, nil),
            Outcome.Duplicate => respond(s, d, 400, nil),
        };
    }
}
