mod domain;
mod repository;
use crate.domain.{Todo, TodoService, Action, Outcome};
use crate.repository.TodoStore;
use core.bytes.{append_range, append_zeros};
use core.http.{matches_at, append_text, append_number, body_length_prefix, find_byte, decimal, response_head};
use core.json.{member, string_end, object_end};

#[link("transport")]
extern "C" fn read_through(var bytes: Array<u8>, delimiter: u32): i32;
#[link("transport")]
extern "C" fn read_exact(var bytes: Array<u8>): i32;
#[link("transport")]
extern "C" fn send_bytes(bytes: Array<u8>): i32;
#[link("transport")]
extern "C" fn finish_reply(close: i32): i32;

interface TodoWriter {
    fn write(self, item: Todo, var out: Array<u8>);
}

class JsonWriter: TodoWriter {
    new() {}
    pub fn write(self, item: Todo, var out: Array<u8>) {
        append_text(out, "{\"id\":");
        append_number(out, item.id);
        append_text(out, ",\"title\":");
        append_range(out, item.title, 0, item.title.len());
        if item.done { append_text(out, ",\"done\":true}"); }
        else { append_text(out, ",\"done\":false}"); }
    }
}

class TodoController {
    service: TodoService
    repository: TodoStore
    writer: TodoWriter

    new() {
        self.writer = JsonWriter.new();
        self.service = TodoService.new();
        self.repository = TodoStore.new();
    }

    fn list(self, var out: Array<u8>) {
        out.push(91);
        for item in self.repository.items {
            if item.id != 0 {
                if out.len() > 1 { out.push(44); }
                self.writer.write(item, out);
            }
        }
        out.push(93);
    }

    fn handle(var self, id: usize, action: Action, title: Array<u8>, var out: Array<u8>): usize {
        var item = Todo.new(id);
        let result = self.service.execute(self.repository, action, title, item);
        return match result {
            Outcome.Created => { self.writer.write(item, out); 201 },
            Outcome.Found => { self.writer.write(item, out); 200 },
            Outcome.Deleted => { append_text(out, "null"); 200 },
            Outcome.Missing => 404,
            Outcome.Duplicate => 409,
        };
    }

    pub fn route(var self, head: Array<u8>, body: Array<u8>, var out: Array<u8>): usize {
        let get = matches_at(head, 0, "GET ");
        let post = matches_at(head, 0, "POST ");
        let patch = matches_at(head, 0, "PATCH ");
        let remove = matches_at(head, 0, "DELETE ");
        if !get && !post && !patch && !remove { return 400; }
        let path = find_byte(head, 0, 32) + 1;
        let end = find_byte(head, path, 32);
        if !matches_at(head, end, " HTTP/1.1\r\n") { return 400; }
        if !matches_at(head, path, "/todos") { return 404; }
        var id: usize = 0;
        if end == path + 6 {
            if get { self.list(out); return 200; }
            if !post { return 404; }
            let count = self.repository.items.len();
            if count == 4096 { return 409; }
            id = count + 1;
        } else {
            if post || !matches_at(head, path + 6, "/") { return 404; }
            id = decimal(head, path + 7, end, 4096);
            if patch && !self.repository.contains(id) { return 404; }
        }
        if get { return self.handle(id, Action.Read, body, out); }
        if remove { return self.handle(id, Action.Delete, body, out); }
        let start = member(body, "title");
        if start != 0 {
            let stop = string_end(body, start);
            if stop <= start + 2 || stop - start > 126 || !object_end(body, stop) { return 400; }
            var title: Array<u8> = [];
            title.reserve(stop - start);
            append_range(title, body, start, stop - start);
            let action = if post { Action.Create } else { Action.Rename };
            return self.handle(id, action, title, out);
        }
        if post { return 400; }
        let flag = member(body, "done");
        if flag == 0 { return 400; }
        if matches_at(body, flag, "true") && object_end(body, flag + 4) {
            return self.handle(id, Action.SetDone(true), body, out);
        }
        if matches_at(body, flag, "false") && object_end(body, flag + 5) {
            return self.handle(id, Action.SetDone(false), body, out);
        }
        return 400;
    }
}

fn read_header(var head: Array<u8>): i32 {
    // Big-endian bytes of the HTTP header terminator.
    unsafe* { return read_through(head, 218762506); }
}

fn main(): i32 {
    var controller = TodoController.new();
    var head: Array<u8> = [];
    var body: Array<u8> = [];
    var out: Array<u8> = [];
    var reply: Array<u8> = [];
    head.reserve(8192);
    append_zeros(head, 8192);
    while true {
        out.clear();
        reply.clear();
        var count = read_header(head);
        while count == -2 { count = read_header(head); }
        if count <= 0 { return 0; }
        let size = body_length_prefix(head, count as usize, 1024);
        var status: usize = 400;
        var close: i32 = 1;
        if size <= 1024 {
            body.clear();
            append_zeros(body, size);
            var result: i32 = 0;
            unsafe* { result = read_exact(body); }
            if result == 0 {
                status = controller.route(head, body, out);
                close = 0;
            }
        }
        if status >= 400 { append_text(out, "{\"error\":true}"); }
        response_head(reply, status, out.len());
        unsafe* { send_bytes(reply); send_bytes(out); }
        unsafe* { if finish_reply(close) != 0 { return 1; } }
    }
    return 0;
}
