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

[Copy]
struct Progress {
    pub completed: i32

    new(completed: i32) {
        self.completed = completed;
    }
}

class Project {
    pub task: Todo

    new(task: Todo) {
        self.task = task;
    }

    pub fn replace(var self, item: Todo) {
        self.task = item;
    }

    pub fn current(self): Todo {
        return self.task;
    }
}

fn create_project(task: Todo): Project {
    return Project.new(task);
}

fn relay(item: Todo): Todo {
    return item;
}

fn select_task(project: Project): Todo {
    return relay(project.current());
}

fn finish(var item: Todo) {
    item.finish();
}

fn install(item: Todo, var project: Project) {
    project.replace(item);
}

fn schedule(var project: Project, item: Todo, ready: bool, var changes: i32) {
    if ready {
        project.replace(item);
        changes += 1;
    }
}

fn check_schedule(ready: bool) {
    var project = Project.new(Todo.new("Draft"));
    var proposal = Todo.new("Publish");
    var changes = 0;
    schedule(project, proposal, ready, changes);
    assert((changes == 1) == ready);
    proposal.finish();
    assert(project.task.done == ready);
    if ready {
        var next = Todo.new("Follow up");
        proposal = next;
    }
    assert(proposal.done != ready && project.task.done == ready);
}

fn main(): i32 {
    check_schedule(true);
    check_schedule(false);

    var task = Todo.new("Read");
    let project = create_project(task);
    let observed = select_task(project);
    finish(task);
    assert(observed.done && project.task.done);

    var pending = Project.new(Todo.new("Draft"));
    var next_task = Todo.new("Revise");
    install(next_task, pending);
    let current = select_task(pending);
    next_task.finish();
    assert(same_identity(current, next_task) && current.done);

    var first = Todo.new("Plan");
    var second = Todo.new("Review");
    let selected = if current.done { second } else { first };
    second.finish();
    assert(selected.done && !first.done);

    var items: Array<Todo> = [];
    items.push(Todo.new("Write"));
    var snapshot = items.clone();
    items[0].finish();
    assert(items[0].done && !snapshot[0].done);

    var progress = Progress.new(1);
    var updated = progress;
    updated.completed += 1;
    assert(progress.completed == 1 && updated.completed == 2);
    return 0;
}
