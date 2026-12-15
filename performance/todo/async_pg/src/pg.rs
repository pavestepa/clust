use std::{
    ffi::{c_char, c_int, c_uint, c_void, CStr, CString},
    io,
    os::fd::{BorrowedFd, OwnedFd},
    ptr,
};

#[derive(Clone, Debug, PartialEq)]
#[cfg_attr(feature = "host", derive(serde::Serialize))]
pub struct Row {
    pub id: i32,
    pub title: String,
    pub done: bool,
}

pub enum Query {
    Insert(String),
    Read,
    Title(String),
    Done(bool),
    Delete,
}

impl Query {
    fn params(&self) -> (&'static CStr, Option<&str>) {
        match self {
            Self::Insert(title) => (
                c"INSERT INTO todo(id,title,done) VALUES ($1,$2,false) RETURNING id,title,done",
                Some(title),
            ),
            Self::Read => (c"SELECT id,title,done FROM todo WHERE id=$1", None),
            Self::Title(title) => (
                c"UPDATE todo SET title=$2 WHERE id=$1 RETURNING id,title,done",
                Some(title),
            ),
            Self::Done(done) => (
                c"UPDATE todo SET done=$2 WHERE id=$1 RETURNING id,title,done",
                Some(if *done { "true" } else { "false" }),
            ),
            Self::Delete => (
                c"DELETE FROM todo WHERE id=$1 RETURNING id,title,done",
                None,
            ),
        }
    }
}

type Pg = *mut c_void;
extern "C" {
    fn PQconnectdb(dsn: *const c_char) -> Pg;
    fn PQstatus(conn: Pg) -> c_int;
    fn PQsocket(conn: Pg) -> c_int;
    fn PQsetnonblocking(conn: Pg, flag: c_int) -> c_int;
    fn PQerrorMessage(conn: Pg) -> *const c_char;
    fn PQfinish(conn: Pg);
    fn PQsendQueryParams(
        conn: Pg,
        sql: *const c_char,
        count: c_int,
        types: *const c_uint,
        values: *const *const c_char,
        lengths: *const c_int,
        formats: *const c_int,
        binary: c_int,
    ) -> c_int;
    fn PQflush(conn: Pg) -> c_int;
    fn PQisBusy(conn: Pg) -> c_int;
    fn PQconsumeInput(conn: Pg) -> c_int;
    fn PQgetResult(conn: Pg) -> Pg;
    fn PQresultStatus(result: Pg) -> c_int;
    fn PQntuples(result: Pg) -> c_int;
    fn PQgetvalue(result: Pg, row: c_int, col: c_int) -> *const c_char;
    fn PQclear(result: Pg);
}

pub struct Session(Pg);
// A connection has one owner and is never accessed concurrently.
unsafe impl Send for Session {}
impl Drop for Session {
    fn drop(&mut self) {
        unsafe { PQfinish(self.0) }
    }
}
impl Session {
    fn error(&self) -> io::Error {
        io::Error::other(
            unsafe { CStr::from_ptr(PQerrorMessage(self.0)) }
                .to_string_lossy()
                .into_owned(),
        )
    }
    pub fn connect(dsn: &CStr) -> io::Result<(Self, OwnedFd)> {
        // Establish all sessions before accepting clients or starting a timer.
        let ptr = unsafe { PQconnectdb(dsn.as_ptr()) };
        if ptr.is_null() {
            return Err(io::Error::other("PQconnectdb failed"));
        }
        let session = Self(ptr);
        unsafe {
            if PQstatus(ptr) != 0 || PQsetnonblocking(ptr, 1) != 0 {
                return Err(session.error());
            }
        }
        // libpq may close its descriptor on failure. Register a duplicate
        // so the descriptor stays valid until deregistration.
        let fd = unsafe { PQsocket(ptr) };
        if fd < 0 {
            return Err(session.error());
        }
        let owned = unsafe { BorrowedFd::borrow_raw(fd) }.try_clone_to_owned()?;
        Ok((session, owned))
    }

    pub fn send(&mut self, id: i32, query: &Query) -> io::Result<()> {
        let (sql, arg) = query.params();
        let key = CString::new(id.to_string())?;
        let param = CString::new(arg.unwrap_or_default())?;
        let values = [key.as_ptr(), param.as_ptr()];
        unsafe {
            if PQsendQueryParams(
                self.0,
                sql.as_ptr(),
                if arg.is_some() { 2 } else { 1 },
                ptr::null(),
                values.as_ptr(),
                ptr::null(),
                ptr::null(),
                0,
            ) != 1
            {
                return Err(self.error());
            }
        }
        Ok(())
    }

    // Consume a complete result only once libpq reports that it cannot block.
    fn next(&mut self, row: &mut Option<Row>) -> io::Result<bool> {
        unsafe {
            let result = PQgetResult(self.0);
            if result.is_null() {
                return Ok(false);
            }
            let valid = PQresultStatus(result) == 2 && PQntuples(result) <= 1;
            if valid && PQntuples(result) == 1 {
                let col = |i| CStr::from_ptr(PQgetvalue(result, 0, i)).to_str().unwrap();
                *row = Some(Row {
                    id: col(0).parse().unwrap(),
                    title: col(1).into(),
                    done: col(2) == "t",
                });
            }
            PQclear(result);
            if !valid {
                return Err(self.error());
            }
            Ok(true)
        }
    }
}

// Both hosts use the same libpq state transitions. A completed query must
// drain the final null result before the session returns to the pool.
pub enum Progress {
    Read,
    Write,
    Done(Option<Row>),
}

#[derive(Default)]
pub struct Pending {
    flushed: bool,
    row: Option<Row>,
}

impl Pending {
    pub fn advance(&mut self, session: &mut Session, readable: bool) -> io::Result<Progress> {
        if !self.flushed {
            match unsafe { PQflush(session.0) } {
                0 => self.flushed = true,
                1 => return Ok(Progress::Write),
                _ => return Err(session.error()),
            }
        }
        if readable && unsafe { PQconsumeInput(session.0) } != 1 {
            return Err(session.error());
        }
        while unsafe { PQisBusy(session.0) } == 0 {
            if !session.next(&mut self.row)? {
                return Ok(Progress::Done(self.row.take()));
            }
        }
        Ok(Progress::Read)
    }
}
