"""Check the Clust SQL boundary against a deterministic transcript, without a server."""
import json
import platform
from bench import BUILD, CLANG, ENV, corpus, frame, run, validate
from latency import split_requests


def literal(data):
    return '"' + ''.join(f'\\x{x:02x}' for x in data) + '"'


def main():
    if not __debug__:
        raise RuntimeError("run with assertions enabled")
    directory = BUILD / "postgres"
    payload, expected = corpus(32)
    calls = []
    for request, (status, response) in zip(split_requests(payload), expected):
        head, body = request.split(b"\r\n\r\n")
        method, path, _ = head.split(b"\r\n")[0].split()
        key = 0 if path == b"/todos" else int(path.split(b"/")[-1])
        action = {b"GET": 3 if key else 1, b"POST": 2, b"PATCH": 5 if b'"done"' in body else 4,
                  b"DELETE": 6}[method]
        result = b"" if status == 404 else json.dumps(response, ensure_ascii=False).encode()
        calls.append(f'{{{action},{key},{literal(body)},{literal(result)}}}')
    driver = directory / "transcript.c"
    driver.write_text('''
#include <assert.h>
#include <string.h>
struct call { int action, key; const char *body, *result; };
static const struct call expected[] = {
''' + ',\n'.join(calls) + '''
};
static size_t index_next;
int query_todo(int action, int key, const void *body, size_t n, void *out, size_t cap) {
    assert(index_next < sizeof expected / sizeof *expected);
    const struct call *entry = &expected[index_next++];
    assert(entry->action == action && entry->key == key);
    assert(strlen(entry->body) == n && (!n || !memcmp(entry->body, body, n)));
    size_t size = strlen(entry->result);
    assert(size <= cap);
    memcpy(out, entry->result, size);
    return (int)size;
}
__attribute__((destructor)) static void verify(void) {
    assert(index_next == sizeof expected / sizeof *expected);
}
''')
    sources = {name: directory / (name + ".ll") for name in ("coli", "puro")}
    if (platform.system(), platform.machine()) == ("Darwin", "arm64"):
        sources["arm64"] = "postgres_arm64.s"
    for name, source in sources.items():
        exe = directory / (name + "-transcript")
        run([*CLANG, source, directory / "transport.o", driver, "-o", exe])
        invalid = frame("POST", "/todos", b'{"title":""}') + frame("PATCH", "/todos/1", b'{"done":2}')
        result = run([exe], input=invalid + payload, capture_output=True, env=ENV, timeout=15)
        validate(result.stdout, [(400, {"error": True})] * 2 + expected)
        print(name, len(calls), "driver calls verified")


if __name__ == "__main__":
    main()
