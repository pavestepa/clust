// One blocking PostgreSQL connection per sequential benchmark process.
// Only session-local tables are created. No external schema is expected.
#include <libpq-fe.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static PGconn *connection;
static void finish(void) { PQfinish(connection); }

static void require_result(PGresult *result, ExecStatusType expected) {
    if (!result || PQresultStatus(result) != expected) {
        fputs("PostgreSQL benchmark query failed\n", stderr);
        PQclear(result);
        exit(2);
    }
}

static void initialize(void) {
    const char *dsn = getenv("TODO_DATABASE_URL");
    if (!dsn || !*dsn) exit(2);
    connection = PQconnectdb(dsn);
    if (!connection || PQstatus(connection) != CONNECTION_OK) {
        fputs("PostgreSQL benchmark connection failed\n", stderr);
        exit(2);
    }
    atexit(finish);
    PGresult *setup = PQexec(connection,
        "SET statement_timeout = '5s'; SET client_encoding = 'UTF8';"
        "CREATE TEMP TABLE benchmark_todos (id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,"
        "title text NOT NULL, done boolean NOT NULL DEFAULT false)");
    require_result(setup, PGRES_COMMAND_OK);
    PQclear(setup);
}

// Both clients validate input before calling. The response is the exact JSON
// returned by the same SQL statement. Zero indicates an absent row.
int32_t query_todo(int32_t action, int32_t id, const unsigned char *body, size_t length,
                  unsigned char *output, size_t capacity) {
    static const char *sql[] = {
        NULL,
        "SELECT coalesce(json_agg(t ORDER BY id),'[]'::json) FROM pg_temp.benchmark_todos t",
        "INSERT INTO pg_temp.benchmark_todos AS t(title) VALUES ($1::json->>'title') RETURNING row_to_json(t)",
        "SELECT row_to_json(t) FROM pg_temp.benchmark_todos t WHERE id=$1::integer",
        "UPDATE pg_temp.benchmark_todos AS t SET title=$2::json->>'title' WHERE id=$1::integer RETURNING row_to_json(t)",
        "UPDATE pg_temp.benchmark_todos AS t SET done=($2::json->>'done')::boolean WHERE id=$1::integer RETURNING row_to_json(t)",
        "DELETE FROM pg_temp.benchmark_todos WHERE id=$1::integer RETURNING 'null'::json"
    };
    if (action < 1 || action > 6 || length > 1024 || (length && memchr(body, 0, length))) exit(2);
    if (!connection) initialize();
    char key[16], json[1025];
    snprintf(key, sizeof key, "%d", id);
    if (length) memcpy(json, body, length);
    json[length] = 0;
    const char *params[] = {action == 2 ? json : key, json};
    int count = action == 1 ? 0 : (action == 4 || action == 5 ? 2 : 1);
    PGresult *row = PQexecParams(connection, sql[action], count, NULL, params, NULL, NULL, 0);
    require_result(row, PGRES_TUPLES_OK);
    int size = 0;
    if (PQntuples(row)) {
        size = PQgetlength(row, 0, 0);
        if (size <= 0 || (size_t)size > capacity) exit(2);
        memcpy(output, PQgetvalue(row, 0, 0), (size_t)size);
    }
    PQclear(row);
    return size;
}
