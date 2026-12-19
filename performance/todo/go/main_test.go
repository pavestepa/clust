package main

import (
	"bytes"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestCRUD(t *testing.T) {
	steps := []struct {
		method   string
		body     string
		want     query
		row      *todo
		status   int
		response string
	}{
		{"POST", "{\"title\":\"Task \\\"A\\\" 🌍\"}", query{insert, "Task \"A\" 🌍"}, &todo{7, "Task \"A\" 🌍", false}, 201, "{\"id\":7,\"title\":\"Task \\\"A\\\" 🌍\",\"done\":false}"},
		{"GET", "", query{sql: read}, &todo{7, "Task \"A\" 🌍", false}, 200, "{\"id\":7,\"title\":\"Task \\\"A\\\" 🌍\",\"done\":false}"},
		{"PATCH", "{\"done\":true}", query{updateDone, "true"}, &todo{7, "Task \"A\" 🌍", true}, 200, "{\"id\":7,\"title\":\"Task \\\"A\\\" 🌍\",\"done\":true}"},
		{"PATCH", "{\"title\":\"new\\nline\"}", query{updateTitle, "new\nline"}, &todo{7, "new\nline", true}, 200, "{\"id\":7,\"title\":\"new\\nline\",\"done\":true}"},
		{"GET", "", query{sql: read}, &todo{7, "new\nline", true}, 200, "{\"id\":7,\"title\":\"new\\nline\",\"done\":true}"},
		{"DELETE", "", query{sql: remove}, &todo{7, "new\nline", true}, 200, "null"},
		{"GET", "", query{sql: read}, nil, 404, "{\"error\":true}"},
	}
	for i, step := range steps {
		count := 0
		h := handler(func(id int32, q query) (*todo, error) {
			count++
			if id != 7 || q != step.want {
				t.Fatalf("step %d: unexpected query for %d: %+v", i, id, q)
			}
			return step.row, nil
		})
		w := httptest.NewRecorder()
		h.ServeHTTP(w, httptest.NewRequest(step.method, "/todos/7", strings.NewReader(step.body)))
		if count != 1 || w.Code != step.status || w.Header().Get("Content-Type") != "application/json" || w.Body.String() != step.response {
			t.Fatalf("step %d: got %d %q after %d queries", i, w.Code, w.Body.String(), count)
		}
	}
}

func TestInvalidRequests(t *testing.T) {
	h := handler(func(int32, query) (*todo, error) {
		t.Fatal("Invalid request reached the database")
		return nil, nil
	})
	for _, test := range [][3]string{
		{"GET", "/todos/0", ""}, {"GET", "/todos/1", "bad"},
		{"PATCH", "/todos/1", "{\"done\":null}"},
		{"POST", "/todos/1", "{\"done\":true}"},
		{"PATCH", "/todos/1", "{\"title\":\"\"}"},
		{"POST", "/todos/1", strings.Repeat("x", 1025)},
	} {
		w := httptest.NewRecorder()
		h.ServeHTTP(w, httptest.NewRequest(test[0], test[1], bytes.NewBufferString(test[2])))
		if w.Code != http.StatusBadRequest || w.Body.String() != "{\"error\":true}" {
			t.Fatal(w.Code, w.Body.String())
		}
	}
}
