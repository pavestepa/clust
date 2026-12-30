mod domain;
mod repository;
use crate.domain.{Todo, TodoService, Action, Outcome};
use crate.repository.TodoStore;
use core.bytes.{appendRange, appendZeros};
use core.http.{matchesAt, appendText, appendNumber, bodyLengthPrefix, findByte, decimal, responseHead};
use core.json.{member, stringEnd, objectEnd};

#[link("transport")]
extern "C" fn readThrough(var bytes: Array<u8>, delimiter: u32): i32;
#[link("transport")]
extern "C" fn readExact(var bytes: Array<u8>): i32;
#[link("transport")]
extern "C" fn sendBytes(bytes: Array<u8>): i32;
#[link("transport")]
extern "C" fn finishReply(close: i32): i32;

interface TodoWriter {
    fn write(self, item: Todo, var out: Array<u8>);
}

class JsonWriter: TodoWriter {
    new() {}
    pub fn write(self, item: Todo, var out: Array<u8>) {
        appendText(out, "{\"id\":");
        appendNumber(out, item.id);
        appendText(out, ",\"title\":");
        appendRange(out, item.title, 0, item.title.len());
        if item.done { appendText(out, ",\"done\":true}"); }
        else { appendText(out, ",\"done\":false}"); }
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
            Outcome.Deleted => { appendText(out, "null"); 200 },
            Outcome.Missing => 404,
            Outcome.Duplicate => 409,
        };
    }

    pub fn route(var self, head: Array<u8>, body: Array<u8>, var out: Array<u8>): usize {
        let get = matchesAt(head, 0, "GET ");
        let post = matchesAt(head, 0, "POST ");
        let patch = matchesAt(head, 0, "PATCH ");
        let remove = matchesAt(head, 0, "DELETE ");
        if !get && !post && !patch && !remove { return 400; }
        let path = findByte(head, 0, 32) + 1;
        let end = findByte(head, path, 32);
        if !matchesAt(head, end, " HTTP/1.1\r\n") { return 400; }
        if !matchesAt(head, path, "/todos") { return 404; }
        var id: usize = 0;
        if end == path + 6 {
            if get { self.list(out); return 200; }
            if !post { return 404; }
            let count = self.repository.items.len();
            if count == 4096 { return 409; }
            id = count + 1;
        } else {
            if post || !matchesAt(head, path + 6, "/") { return 404; }
            id = decimal(head, path + 7, end, 4096);
            if patch && !self.repository.contains(id) { return 404; }
        }
        if get { return self.handle(id, Action.Read, body, out); }
        if remove { return self.handle(id, Action.Delete, body, out); }
        let start = member(body, "title");
        if start != 0 {
            let stop = stringEnd(body, start);
            if stop <= start + 2 || stop - start > 126 || !objectEnd(body, stop) { return 400; }
            var title: Array<u8> = [];
            title.reserve(stop - start);
            appendRange(title, body, start, stop - start);
            let action = if post { Action.Create } else { Action.Rename };
            return self.handle(id, action, title, out);
        }
        if post { return 400; }
        let flag = member(body, "done");
        if flag == 0 { return 400; }
        if matchesAt(body, flag, "true") && objectEnd(body, flag + 4) {
            return self.handle(id, Action.SetDone(true), body, out);
        }
        if matchesAt(body, flag, "false") && objectEnd(body, flag + 5) {
            return self.handle(id, Action.SetDone(false), body, out);
        }
        return 400;
    }
}

fn readHeader(var head: Array<u8>): i32 {
    // Big-endian bytes of the HTTP header terminator.
    unsafe* { return readThrough(head, 218762506); }
}

fn main(): i32 {
    var controller = TodoController.new();
    var head: Array<u8> = [];
    var body: Array<u8> = [];
    var out: Array<u8> = [];
    var reply: Array<u8> = [];
    head.reserve(8192);
    appendZeros(head, 8192);
    while true {
        out.clear();
        reply.clear();
        var count = readHeader(head);
        while count == -2 { count = readHeader(head); }
        if count <= 0 { return 0; }
        let size = bodyLengthPrefix(head, count as usize, 1024);
        var status: usize = 400;
        var close: i32 = 1;
        if size <= 1024 {
            body.clear();
            appendZeros(body, size);
            var result: i32 = 0;
            unsafe* { result = readExact(body); }
            if result == 0 {
                status = controller.route(head, body, out);
                close = 0;
            }
        }
        if status >= 400 { appendText(out, "{\"error\":true}"); }
        responseHead(reply, status, out.len());
        unsafe* { sendBytes(reply); sendBytes(out); }
        unsafe* { if finishReply(close) != 0 { return 1; } }
    }
    return 0;
}
