mod domain;
mod repository;
use crate.domain.{Todo, TodoService, Action, Outcome};
use crate.repository.TodoStore;

fn found(outcome: Outcome) {
    assert(match outcome { Outcome.Found => true, _ => false });
}

fn main(): i32 {
    let service = TodoService.new();
    var store = TodoStore.new();
    let title: Array<u8> = [34, 97, 98, 99, 34];
    let short: Array<u8> = [34, 122, 34];
    var item = Todo.new(1);
    assert(match service.execute(store, Action.Create, title, item) {
        Outcome.Created => true, _ => false,
    });
    // Neither the input nor a returned snapshot may alias repository storage.
    item.title[1] = 120;
    assert(title[1] == 97);
    var snapshot = Todo.new(1);
    found(service.execute(store, Action.Read, title, snapshot));
    assert(snapshot.title[1] == 97 && !snapshot.done);
    found(service.execute(store, Action.SetDone(true), title, item));
    assert(item.title.len() == 5 && item.title[1] == 97 && item.done);
    assert(!snapshot.done && snapshot.title[1] == 97);
    // Repeated flags and equal, shorter and longer titles preserve other fields.
    found(service.execute(store, Action.SetDone(true), title, item));
    found(service.execute(store, Action.Rename, short, item));
    assert(item.title.len() == 3 && item.title[1] == 122 && item.done);
    assert(snapshot.title.len() == 5 && snapshot.title[1] == 97);
    found(service.execute(store, Action.Rename, short, item));
    found(service.execute(store, Action.Rename, title, item));
    assert(item.title.len() == 5 && item.title[1] == 97 && item.done);
    item.title[1] = 121;
    found(service.execute(store, Action.SetDone(false), title, item));
    assert(!item.done && item.title[1] == 97);
    assert(match service.execute(store, Action.Delete, title, item) {
        Outcome.Deleted => true, _ => false,
    });
    assert(snapshot.title[1] == 97 && item.title[1] == 97);
    assert(match service.execute(store, Action.Rename, short, item) {
        Outcome.Missing => true, _ => false,
    });
    assert(match service.execute(store, Action.SetDone(true), title, item) {
        Outcome.Missing => true, _ => false,
    });
    assert(!item.done && item.title[1] == 97);
    return 0;
}
