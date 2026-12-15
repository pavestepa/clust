pub use crate::pg::Query;
use crate::pg::{Pending, Progress, Row, Session};
use std::{ffi::CString, io, os::fd::OwnedFd, sync::Mutex};
use tokio::{io::unix::AsyncFd, sync::Semaphore};

struct Connection {
    session: Session,
    socket: AsyncFd<OwnedFd>,
}

async fn execute(connection: &mut Connection, id: i32, query: Query) -> io::Result<Option<Row>> {
    let Connection { session, socket } = connection;
    session.send(id, &query)?;
    let mut pending = Pending::default();
    let mut state = pending.advance(session, false)?;
    loop {
        match state {
            Progress::Done(row) => return Ok(row),
            Progress::Write => {
                let mut ready = socket.writable_mut().await?;
                state = pending.advance(session, false)?;
                if matches!(state, Progress::Write) {
                    ready.clear_ready();
                }
            }
            Progress::Read => {
                let mut ready = socket.readable_mut().await?;
                state = pending.advance(session, true)?;
                if matches!(state, Progress::Read) {
                    ready.clear_ready();
                }
            }
        }
    }
}

pub struct Pool {
    sessions: Mutex<Vec<Connection>>,
    slots: Semaphore,
}
impl Pool {
    pub fn new(size: usize, dsn: &str) -> io::Result<Self> {
        let url = CString::new(dsn)?;
        let sessions = (0..size)
            .map(|_| {
                let (session, socket) = Session::connect(&url)?;
                // AsyncFd owns the duplicate for the entire registration.
                let socket = unsafe { AsyncFd::register(socket) }?;
                Ok(Connection { session, socket })
            })
            .collect::<io::Result<Vec<_>>>()?;
        Ok(Self {
            sessions: Mutex::new(sessions),
            slots: Semaphore::new(size),
        })
    }

    pub async fn query(&self, id: i32, query: Query) -> io::Result<Option<Row>> {
        let permit = self.slots.acquire().await.map_err(io::Error::other)?;
        let mut session = self.sessions.lock().unwrap().pop().unwrap();
        // Keep the permit unavailable on cancellation or failure. Never hand a
        // connection with unread results to the next HTTP request.
        permit.forget();
        let row = execute(&mut session, id, query).await?;
        self.sessions.lock().unwrap().push(session);
        self.slots.add_permits(1);
        Ok(row)
    }
}
