// Command todo-go serves the concurrent Todo benchmark's HTTP/1.1 workload.
package main

import (
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"strconv"
	"strings"
)

type todo struct {
	ID    int32  `json:"id"`
	Title string `json:"title"`
	Done  bool   `json:"done"`
}

type query struct {
	sql string
	arg string
}

// Match async_pg/src/pg.rs. Each request issues one autocommitted query.
const (
	insert      = "INSERT INTO todo(id,title,done) VALUES ($1,$2,false) RETURNING id,title,done"
	read        = "SELECT id,title,done FROM todo WHERE id=$1"
	updateTitle = "UPDATE todo SET title=$2 WHERE id=$1 RETURNING id,title,done"
	updateDone  = "UPDATE todo SET done=$2 WHERE id=$1 RETURNING id,title,done"
	remove      = "DELETE FROM todo WHERE id=$1 RETURNING id,title,done"
)

func decode(r *http.Request) (query, bool) {
	switch r.Method {
	case http.MethodGet:
		return query{sql: read}, r.ContentLength == 0
	case http.MethodDelete:
		return query{sql: remove}, r.ContentLength == 0
	case http.MethodPost, http.MethodPatch:
		if r.ContentLength <= 0 || r.ContentLength > 1024 {
			return query{}, false
		}
		body := make([]byte, r.ContentLength)
		if _, err := io.ReadFull(r.Body, body); err != nil {
			return query{}, false
		}
		var fields map[string]any
		if json.Unmarshal(body, &fields) != nil || len(fields) != 1 {
			return query{}, false
		}
		if title, ok := fields["title"].(string); ok {
			if len(title) == 0 || len(title) > 256 {
				return query{}, false
			}
			for i := 0; i < len(title); i++ {
				if title[i] < 32 && title[i] != '\n' {
					return query{}, false
				}
			}
			if r.Method == http.MethodPost {
				return query{insert, title}, true
			}
			return query{updateTitle, title}, true
		}
		if done, ok := fields["done"].(bool); ok && r.Method == http.MethodPatch {
			return query{updateDone, strconv.FormatBool(done)}, true
		}
	}
	return query{}, false
}

type handler func(int32, query) (*todo, error)

func (execute handler) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	w.Header()["Date"] = nil
	path, ok := strings.CutPrefix(r.URL.Path, "/todos/")
	id, err := strconv.ParseInt(path, 10, 32)
	q, valid := decode(r)
	if !ok || err != nil || id <= 0 || !valid {
		fail(w, http.StatusBadRequest)
		return
	}
	row, err := execute(int32(id), q)
	if err != nil {
		log.Print(err)
		fail(w, http.StatusInternalServerError)
		return
	}
	if row == nil {
		fail(w, http.StatusNotFound)
		return
	}
	if q.sql == remove {
		row = nil
	}
	body, err := json.Marshal(row)
	if err != nil {
		fail(w, http.StatusInternalServerError)
		return
	}
	if q.sql == insert {
		w.WriteHeader(http.StatusCreated)
	}
	w.Write(body)
}

func fail(w http.ResponseWriter, status int) {
	w.WriteHeader(status)
	io.WriteString(w, `{"error":true}`)
}

func main() {
	if len(os.Args) != 4 || os.Args[1] != "serve" || os.Args[3] != "go" {
		log.Fatal("Usage: todo-go serve <pool size> go")
	}
	size, err := strconv.Atoi(os.Args[2])
	if err != nil || size <= 0 || os.Getenv("TODO_DATABASE_URL") == "" {
		log.Fatal("Expected a positive pool size and TODO_DATABASE_URL")
	}
	pool := make(chan *session, size)
	for i := 0; i < size; i++ {
		conn, err := connect(os.Getenv("TODO_DATABASE_URL"))
		if err != nil {
			log.Fatal(err)
		}
		pool <- conn
	}
	serve := handler(func(id int32, q query) (*todo, error) {
		conn := <-pool
		row, err := conn.execute(id, q)
		if err != nil {
			// A failed session may have unread results. Do not return it to the pool.
			return nil, err
		}
		pool <- conn
		return row, nil
	})
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		log.Fatal(err)
	}
	fmt.Println(listener.Addr().(*net.TCPAddr).Port)
	log.Fatal(http.Serve(listener, serve))
}
