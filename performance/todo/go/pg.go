package main

/*
#include <stdlib.h>
#include <libpq-fe.h>

static int sendParams(PGconn *db, const char *sql, const char *key, const char *arg) {
    const char *values[] = {key, arg};
    return PQsendQueryParams(db, sql, arg ? 2 : 1, NULL, values, NULL, NULL, 0);
}
*/
import "C"

import (
	"errors"
	"os"
	"strconv"
	"syscall"
	"unsafe"
)

// One goroutine at a time owns a session. Use the Go poller on a duplicate
// descriptor so libpq retains ownership of its nonblocking socket.
type session struct {
	db     *C.PGconn
	socket syscall.RawConn
}

func connect(dsn string) (*session, error) {
	url := C.CString(dsn)
	defer C.free(unsafe.Pointer(url))
	db := C.PQconnectdb(url)
	if db == nil {
		return nil, errors.New("PQconnectdb failed")
	}
	if C.PQstatus(db) != C.CONNECTION_OK || C.PQsetnonblocking(db, 1) != 0 {
		err := errors.New(C.GoString(C.PQerrorMessage(db)))
		C.PQfinish(db)
		return nil, err
	}
	fd, err := syscall.Dup(int(C.PQsocket(db)))
	if err != nil {
		C.PQfinish(db)
		return nil, err
	}
	syscall.CloseOnExec(fd)
	file := os.NewFile(uintptr(fd), "libpq")
	socket, err := file.SyscallConn()
	if err != nil {
		file.Close()
		C.PQfinish(db)
		return nil, err
	}
	return &session{db, socket}, nil
}

func (s *session) execute(id int32, q query) (*todo, error) {
	db := s.db
	failure := func() error { return errors.New(C.GoString(C.PQerrorMessage(db))) }
	sql := C.CString(q.sql)
	key := C.CString(strconv.Itoa(int(id)))
	var arg *C.char
	if q.arg != "" {
		arg = C.CString(q.arg)
	}
	sent := C.sendParams(db, sql, key, arg)
	C.free(unsafe.Pointer(sql))
	C.free(unsafe.Pointer(key))
	C.free(unsafe.Pointer(arg))
	if sent != 1 {
		return nil, failure()
	}

	flushed := C.PQflush(db)
	if flushed == 1 {
		err := s.socket.Write(func(uintptr) bool {
			flushed = C.PQflush(db)
			return flushed != 1
		})
		if err != nil {
			return nil, err
		}
	}
	if flushed != 0 {
		return nil, failure()
	}

	var row *todo
	var queryErr error
	err := s.socket.Read(func(uintptr) bool {
		if C.PQconsumeInput(db) != 1 {
			queryErr = failure()
			return true
		}
		for C.PQisBusy(db) == 0 {
			result := C.PQgetResult(db)
			if result == nil {
				return true
			}
			if C.PQresultStatus(result) != C.PGRES_TUPLES_OK || C.PQntuples(result) > 1 {
				queryErr = errors.New(C.GoString(C.PQresultErrorMessage(result)))
			} else if C.PQntuples(result) == 1 {
				key, parseErr := strconv.ParseInt(C.GoString(C.PQgetvalue(result, 0, 0)), 10, 32)
				if parseErr != nil {
					queryErr = parseErr
				}
				row = &todo{int32(key), C.GoString(C.PQgetvalue(result, 0, 1)), C.GoString(C.PQgetvalue(result, 0, 2)) == "t"}
			}
			C.PQclear(result)
		}
		return false
	})
	if err != nil {
		return nil, err
	}
	return row, queryErr
}
