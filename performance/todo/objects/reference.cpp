// C++20 reference for the collection replay. Use the Clust byte transport
// and HTTP profile. Store each validated title as a quoted JSON token.
#include <charconv>
#include <cstdint>
#include <string>
#include <string_view>
#include <vector>

using std::size_t;
using std::string;
using View = std::string_view;

extern "C" {
int read_through(unsigned char *, size_t, uint32_t);
int read_exact(unsigned char *, size_t);
int send_bytes(const unsigned char *, size_t);
int finish_reply(int);
}

static bool decimal(View text, unsigned limit, unsigned &number) {
    auto end = text.data() + text.size();
    auto result = std::from_chars(text.data(), end, number);
    return result.ec == std::errc{} && result.ptr == end && number <= limit;
}

static bool field(View key, View expected) {
    if (key.size() != expected.size()) return false;
    for (size_t i = 0; i < key.size(); ++i)
        if ((key[i] | 32) != expected[i]) return false;
    return true;
}

static bool header(View text, View &line, unsigned &length) {
    auto end = text.find("\r\n");
    if (end == View::npos || end < 11) return false;
    line = text.substr(0, end);
    if (!line.ends_with(" HTTP/1.1")) return false;
    for (unsigned char c : line) if (c < 32 || c == 127) return false;
    text.remove_prefix(end + 2);
    bool host = false, size = false;
    length = 0;
    while ((end = text.find("\r\n")) != View::npos) {
        if (!end) return host && text.size() == 2;
        View part = text.substr(0, end);
        text.remove_prefix(end + 2);
        auto colon = part.find(':');
        if (colon == View::npos || !colon) return false;
        View key = part.substr(0, colon);
        for (char c : key)
            if (c != '-' && !(c >= '0' && c <= '9') &&
                !((c | 32) >= 'a' && (c | 32) <= 'z')) return false;
        View value = part.substr(colon + 1);
        for (unsigned char c : value) if ((c < 32 && c != 9) || c == 127) return false;
        while (value.starts_with(' ') || value.starts_with('\t')) value.remove_prefix(1);
        while (value.ends_with(' ') || value.ends_with('\t')) value.remove_suffix(1);
        if (field(key, "transfer-encoding")) return false;
        if (field(key, "host")) {
            if (host || value.empty()) return false;
            host = true;
        }
        if (field(key, "content-length")) {
            if (size || !decimal(value, 1024, length)) return false;
            size = true;
        }
    }
    return false;
}

static bool hex4(View &v, unsigned &code) {
    if (v.size() < 4) return false;
    auto end = v.data() + 4;
    auto result = std::from_chars(v.data(), end, code, 16);
    if (result.ec != std::errc{} || result.ptr != end) return false;
    v.remove_prefix(4);
    return true;
}

static bool title(View v) {
    if (v.size() <= 2 || v.size() > 126 || v.front() != '"' || v.back() != '"') return false;
    v.remove_prefix(1);
    v.remove_suffix(1);
    while (!v.empty()) {
        unsigned char c = v.front();
        v.remove_prefix(1);
        if (c < 32 || c == '"') return false;
        if (c == '\\') {
            if (v.empty()) return false;
            char escape = v.front();
            v.remove_prefix(1);
            if (escape != 'u') {
                if (View("\"\\/bfnrt").find(escape) == View::npos) return false;
                continue;
            }
            unsigned code;
            if (!hex4(v, code) || (code >= 0xdc00 && code <= 0xdfff)) return false;
            if (code >= 0xd800 && code < 0xdc00) {
                if (!v.starts_with("\\u")) return false;
                v.remove_prefix(2);
                if (!hex4(v, code) || code < 0xdc00 || code > 0xdfff) return false;
            }
        } else if (c >= 128) {
            unsigned n = c < 224 ? 1 : c < 240 ? 2 : 3;
            if (c < 194 || c > 244 || v.size() < n) return false;
            unsigned char first = v.front();
            if ((c == 224 && first < 160) || (c == 237 && first > 159) ||
                (c == 240 && first < 144) || (c == 244 && first > 143)) return false;
            for (unsigned i = 0; i < n; ++i)
                if ((v[i] & 192) != 128) return false;
            v.remove_prefix(n);
        }
    }
    return true;
}

static View trim(View v) {
    constexpr View space = " \t\r\n";
    auto start = v.find_first_not_of(space);
    if (start == View::npos) return {};
    return v.substr(start, v.find_last_not_of(space) + 1 - start);
}

static void number(string &out, size_t n) {
    char text[24];
    out.append(text, std::to_chars(text, text + sizeof text, n).ptr);
}

struct Item {
    unsigned id;
    string name;
    bool done;
    void write(string &out) const {
        out += "{\"id\":";
        number(out, id);
        out += ",\"title\":";
        out += name;
        out += done ? ",\"done\":true}" : ",\"done\":false}";
    }
};

static int route(std::vector<Item> &rows, View line, View body, string &out) {
    line.remove_suffix(9);
    auto split = line.find(' ');
    if (split == View::npos) return 400;
    View verb = line.substr(0, split), path = line.substr(split + 1);
    bool post = verb == "POST";
    if (!post && verb != "GET" && verb != "DELETE" && verb != "PATCH") return 400;
    unsigned id;
    if (path == "/todos") {
        if (verb == "GET") {
            out += '[';
            for (const auto &row : rows) if (row.id) {
                if (out.size() > 1) out += ',';
                row.write(out);
            }
            out += ']';
            return 200;
        }
        if (!post) return 404;
        if (rows.size() == 4096) return 409;
        id = rows.size() + 1;
    } else {
        if (post || !path.starts_with("/todos/") ||
            !decimal(path.substr(7), 4096, id) || !id || id > rows.size()) return 404;
        auto &row = rows[id - 1];
        if (!row.id) return 404;
        if (verb == "GET") { row.write(out); return 200; }
        if (verb == "DELETE") { row = {}; out += "null"; return 200; }
    }
    body = trim(body);
    if (!body.starts_with('{') || !body.ends_with('}')) return 400;
    body = body.substr(1, body.size() - 2);
    auto colon = body.find(':');
    if (colon == View::npos) return 400;
    View key = trim(body.substr(0, colon)), value = trim(body.substr(colon + 1));
    if (key == "\"title\"" && title(value)) {
        if (post) rows.push_back({id, string(value), false});
        else rows[id - 1].name = value;
    } else if (!post && key == "\"done\"" && (value == "true" || value == "false")) {
        rows[id - 1].done = value == "true";
    } else return 400;
    rows[id - 1].write(out);
    return post ? 201 : 200;
}

int main() {
    unsigned char head[8192], body[1024];
    std::vector<Item> rows;
    string out, reply;
    for (;;) {
        int n = read_through(head, sizeof head, 0x0d0a0d0a);
        if (n == -2) continue;
        if (n <= 0) return 0;
        out.clear();
        View line;
        unsigned length;
        bool valid = header(View(reinterpret_cast<char *>(head), n), line, length)
                     && read_exact(body, length) == 0;
        int code = valid ? route(rows, line, View(reinterpret_cast<char *>(body), length), out) : 400;
        if (code >= 400) out = "{\"error\":true}";
        reply = code == 200 ? "HTTP/1.1 200 OK" : code == 201 ? "HTTP/1.1 201 Created" :
                code == 404 ? "HTTP/1.1 404 Not Found" : code == 409 ? "HTTP/1.1 409 Conflict" :
                "HTTP/1.1 400 Bad Request";
        reply += "\r\nContent-Type: application/json\r\nContent-Length: ";
        number(reply, out.size());
        reply += "\r\n\r\n";
        for (const auto *part : {&reply, &out})
            send_bytes(reinterpret_cast<const unsigned char *>(part->data()), part->size());
        if (finish_reply(!valid)) return 1;
    }
}
