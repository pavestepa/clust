#include "provider.h"
#include <expat.h>

#define SYMBOLS(X) X(XML_ParserCreate) X(XML_ParserFree) X(XML_SetUserData) \
    X(XML_SetElementHandler) X(XML_SetCharacterDataHandler) X(XML_Parse) \
    X(XML_StopParser) X(XML_SetStartDoctypeDeclHandler)
#ifdef __APPLE__
PROVIDER(SYMBOLS, "/usr/lib/libexpat.1.dylib", NULL)
#else
PROVIDER(SYMBOLS, "libexpat.so.1", NULL)
#endif

// Expat validates structure and expands predefined and numeric entities.
// XML forbids NUL, so terminated strings delimit the private event buffer.
typedef struct {
    XML_Parser parser;
    uint8_t *out;
    size_t size, used;
    int depth, error, text;
} Events;

enum { INVALID_XML = -38 };

static void stop(Events *e, int status) {
    if (!e->error) {
        e->error = status;
        api.XML_StopParser(e->parser, XML_FALSE);
    }
}

static void emit(Events *e, const char *s, size_t n) {
    if (e->error) return;
    if (n > e->size - e->used) { stop(e, OVERFLOW); return; }
    memcpy(e->out + e->used, s, n);
    e->used += n;
}

static void XMLCALL begin(void *ctx, const char *name, const char **attrs) {
    Events *e = ctx;
    if (++e->depth > 128) { stop(e, INVALID_XML); return; }
    e->text = 0;
    emit(e, "\1", 1);
    emit(e, name, strlen(name) + 1);
    for (; *attrs && !e->error; attrs++) emit(e, *attrs, strlen(*attrs) + 1);
    emit(e, "", 1);
}

static void XMLCALL end(void *ctx, const char *name) {
    Events *e = ctx;
    e->depth--;
    e->text = 0;
    emit(e, "\2", 1);
    emit(e, name, strlen(name) + 1);
}

static void XMLCALL characters(void *ctx, const char *text, int len) {
    Events *e = ctx;
    if (!len || e->error) return;
    if (e->text) e->used--;
    else emit(e, "\3", 1);
    emit(e, text, (size_t)len);
    emit(e, "", 1);
    e->text = 1;
}

static void XMLCALL doctype(void *ctx, const char *name, const char *sys,
                            const char *pub, int subset) {
    (void)name; (void)sys; (void)pub; (void)subset;
    stop(ctx, INVALID_XML);
}

int64_t clust_std_xml_v1(const char *data, size_t n, uint8_t *out, size_t size) {
    if (!available()) return UNAVAILABLE;
    if (!n || n > INT_MAX || memchr(data, 0, n)) return INVALID_XML;
    XML_Parser p = api.XML_ParserCreate("UTF-8");
    if (!p) return EXHAUSTED;
    Events events = {.parser = p, .out = out, .size = size};
    api.XML_SetUserData(p, &events);
    api.XML_SetElementHandler(p, begin, end);
    api.XML_SetCharacterDataHandler(p, characters);
    api.XML_SetStartDoctypeDeclHandler(p, doctype);
    int ok = api.XML_Parse(p, data, (int)n, XML_TRUE) == XML_STATUS_OK;
    api.XML_ParserFree(p);
    if (events.error) return events.error;
    return ok ? (int64_t)events.used : INVALID_XML;
}
