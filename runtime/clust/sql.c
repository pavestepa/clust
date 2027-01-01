#include "provider.h"
#include <sqlite3.h>

#define SYMBOLS(X) X(sqlite3_open_v2) X(sqlite3_close) X(sqlite3_errmsg) \
    X(sqlite3_prepare_v2) X(sqlite3_step) X(sqlite3_finalize) X(sqlite3_reset) \
    X(sqlite3_clear_bindings) X(sqlite3_bind_parameter_count) X(sqlite3_bind_null) \
    X(sqlite3_bind_int64) X(sqlite3_bind_double) X(sqlite3_bind_text) X(sqlite3_bind_blob) \
    X(sqlite3_column_count) X(sqlite3_column_name) X(sqlite3_column_type) \
    X(sqlite3_column_text) X(sqlite3_column_blob) X(sqlite3_column_bytes) \
    X(sqlite3_column_int64) X(sqlite3_column_double) X(sqlite3_changes) \
    X(sqlite3_last_insert_rowid) X(sqlite3_get_autocommit) X(sqlite3_exec)
#ifdef __APPLE__
PROVIDER(SYMBOLS, "/usr/lib/libsqlite3.dylib", NULL)
#else
PROVIDER(SYMBOLS, "libsqlite3.so.0", NULL)
#endif

// Statements hold their own reference to the connection. No column pointer
// crosses the ABI or survives a step. Each owner is used synchronously.
typedef struct Resource {
    size_t refs;
    sqlite3 *db;
    sqlite3_stmt *stmt;
    struct Resource *owner;
    int state;
} Resource;

static int status(int rc) { return rc == SQLITE_OK ? 0 : -1000 - rc; }

uint64_t clust_std_sql_new_v1(void) {
    Resource *r = calloc(1, sizeof(*r));
    if (r) r->refs = 1;
    return (uintptr_t)r;
}

static int finish(Resource *r) {
    if (r->stmt) {
        int rc = api.sqlite3_finalize(r->stmt);
        r->stmt = NULL;
        return status(rc);
    }
    if (r->db) {
        int rc = api.sqlite3_close(r->db);
        if (!rc) r->db = NULL;
        return status(rc);
    }
    return 0;
}

void clust_std_sql_ref_v1(uint64_t id, int32_t retain) {
    Resource *r = (Resource *)(uintptr_t)id;
    if (!r) return;
    if (retain) r->refs++;
    else if (!--r->refs) {
        finish(r);
        if (r->owner) clust_std_sql_ref_v1((uintptr_t)r->owner, 0);
        free(r);
    }
}

int32_t clust_std_sql_init_v1(uint64_t id, uint64_t parent, const char *s, size_t n) {
    Resource *r = (Resource *)(uintptr_t)id, *db = (Resource *)(uintptr_t)parent;
    if (!available()) return UNAVAILABLE;
    if (!r || r->owner || r->db || n < 2 || n > INT_MAX || s[n-1] || memchr(s, 0, n-1))
        return INVALID;
    if (!db) {
        int flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX;
        return status(api.sqlite3_open_v2(s, &r->db, flags, NULL));
    }
    if (!db->db) return INVALID;
    const char *tail = NULL;
    int rc = api.sqlite3_prepare_v2(db->db, s, (int)n, &r->stmt, &tail);
    if (rc) return status(rc);
    if (!r->stmt) return INVALID;
    while (*tail == ' ' || *tail == '\t' || *tail == '\r' || *tail == '\n') tail++;
    if (*tail) { finish(r); return INVALID; }
    r->owner = db;
    db->refs++;
    return 0;
}

static int column(Resource *r, size_t i) {
    return r && r->stmt && i < (size_t)api.sqlite3_column_count(r->stmt);
}

int64_t clust_std_sql_control_v1(uint64_t id, int32_t op, size_t index) {
    Resource *r = (Resource *)(uintptr_t)id;
    if (!r) return INVALID;
    if (op == 0) return finish(r);
    if (r->db) {
        if (op == 6) return api.sqlite3_last_insert_rowid(r->db);
        if (op == 7) return api.sqlite3_changes(r->db);
        if (op == 8 && !api.sqlite3_get_autocommit(r->db))
            return status(api.sqlite3_exec(r->db, "ROLLBACK", NULL, NULL, NULL));
        return INVALID;
    }
    if (!r->stmt) return INVALID;
    switch (op) {
    case 1:
        if (r->state && r->state != SQLITE_ROW) return INVALID;
        r->state = api.sqlite3_step(r->stmt);
        if (r->state == SQLITE_ROW) return 1;
        if (r->state == SQLITE_DONE) return 0;
        return status(r->state);
    case 2:
        api.sqlite3_reset(r->stmt);
        r->state = 0;
        return status(api.sqlite3_clear_bindings(r->stmt));
    case 3: return api.sqlite3_column_count(r->stmt);
    case 4: return column(r, index) && r->state == SQLITE_ROW ?
                   api.sqlite3_column_type(r->stmt, (int)index) : INVALID;
    case 5: return api.sqlite3_bind_parameter_count(r->stmt);
    default: return INVALID;
    }
}

int32_t clust_std_sql_bind_v1(uint64_t id, size_t index, int32_t kind, int64_t integer,
                              double real, const char *data, size_t n) {
    Resource *r = (Resource *)(uintptr_t)id;
    if (!r || !r->stmt || r->state || !index || index > INT_MAX || n > INT_MAX) return INVALID;
    if (!data) data = "";
    int i = (int)index;
    switch (kind) {
    case SQLITE_INTEGER: return status(api.sqlite3_bind_int64(r->stmt, i, integer));
    case SQLITE_FLOAT: return status(api.sqlite3_bind_double(r->stmt, i, real));
    case SQLITE_NULL: return status(api.sqlite3_bind_null(r->stmt, i));
    case SQLITE_TEXT: return status(api.sqlite3_bind_text(r->stmt, i, data, (int)n, SQLITE_TRANSIENT));
    case SQLITE_BLOB: return status(api.sqlite3_bind_blob(r->stmt, i, data, (int)n, SQLITE_TRANSIENT));
    default: return INVALID;
    }
}

int64_t clust_std_sql_integer_v1(uint64_t id, size_t i) {
    Resource *r = (Resource *)(uintptr_t)id;
    if (!column(r, i) || r->state != SQLITE_ROW) return 0;
    return api.sqlite3_column_int64(r->stmt, (int)i);
}

double clust_std_sql_real_v1(uint64_t id, size_t i) {
    Resource *r = (Resource *)(uintptr_t)id;
    if (!column(r, i) || r->state != SQLITE_ROW) return 0;
    return api.sqlite3_column_double(r->stmt, (int)i);
}

int64_t clust_std_sql_bytes_v1(uint64_t id, int32_t kind, size_t index, uint8_t *out, size_t cap) {
    Resource *r = (Resource *)(uintptr_t)id;
    if (!r) return INVALID;
    const void *data;
    size_t length;
    if (kind == 0 && r->db) {
        data = api.sqlite3_errmsg(r->db);
        length = data ? strlen(data) : 0;
    } else if (kind == 1 && column(r, index)) {
        data = api.sqlite3_column_name(r->stmt, (int)index);
        length = data ? strlen(data) : 0;
    } else {
        if (!column(r, index) || r->state != SQLITE_ROW ||
            (kind != SQLITE_TEXT && kind != SQLITE_BLOB) ||
            api.sqlite3_column_type(r->stmt, (int)index) != kind) return INVALID;
        data = kind == SQLITE_BLOB ? api.sqlite3_column_blob(r->stmt, (int)index)
                                   : api.sqlite3_column_text(r->stmt, (int)index);
        length = (size_t)api.sqlite3_column_bytes(r->stmt, (int)index);
    }
    if (!data && (kind != SQLITE_BLOB || length)) return EXHAUSTED;
    if (cap && cap < length) return OVERFLOW;
    if (cap && length) memcpy(out, data, length);
    return (int64_t)length;
}
