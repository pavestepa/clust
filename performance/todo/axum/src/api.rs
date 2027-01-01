// Keep the two HTTP stacks on the same validation, SQL and response paths.
#[path = "../../domain.rs"]
mod domain;

#[derive(Default)]
pub struct Backend {
    #[cfg(not(feature = "postgres"))]
    store: domain::Store,
    #[cfg(feature = "postgres")]
    output: Vec<u8>,
}

pub fn error(status: u16) -> (u16, Vec<u8>) {
    (status, br#"{"error":true}"#.to_vec())
}

impl Backend {
    pub fn route(&mut self, method: &str, id: Option<usize>, body: &[u8]) -> (u16, Vec<u8>) {
        if matches!(id, Some(0 | 4097..)) {
            return error(404);
        }
        let status = if method == "POST" { 201 } else { 200 };
        match self.execute(method, id, body) {
            Ok(bytes) => (status, bytes),
            Err(code) => error(code),
        }
    }

    #[cfg(not(feature = "postgres"))]
    fn execute(&mut self, method: &str, id: Option<usize>, body: &[u8]) -> Result<Vec<u8>, u16> {
        Ok(match (method, id) {
            ("GET", None) => serde_json::to_vec(&self.store.list()),
            ("POST", None) => serde_json::to_vec(self.store.create(body)?),
            ("GET" | "PATCH" | "DELETE", Some(id)) => {
                serde_json::to_vec(&self.store.item(id, method, body)?)
            }
            _ => return Err(404),
        }
        .unwrap())
    }

    #[cfg(feature = "postgres")]
    fn execute(&mut self, method: &str, id: Option<usize>, body: &[u8]) -> Result<Vec<u8>, u16> {
        extern "C" {
            fn query_todo(
                action: i32,
                id: i32,
                input: *const u8,
                len: usize,
                output: *mut u8,
                cap: usize,
            ) -> i32;
        }
        let action = match (method, id) {
            ("GET", None) => 1,
            ("POST", None) => {
                domain::title(body).ok_or(400u16)?;
                2
            }
            ("GET", Some(_)) => 3,
            ("PATCH", Some(_)) if domain::title(body).is_some() => 4,
            ("PATCH", Some(_)) => {
                serde_json::from_slice::<domain::Done>(body).map_err(|_| 400u16)?;
                5
            }
            ("DELETE", Some(_)) => 6,
            _ => return Err(404),
        };
        self.output.resize(1 << 20, 0);
        // SAFETY: the benchmark runs one request at a time under the backend
        // mutex. Neither caller-owned span is retained by the driver.
        let n = unsafe {
            query_todo(
                action,
                id.unwrap_or(0) as i32,
                body.as_ptr(),
                body.len(),
                self.output.as_mut_ptr(),
                self.output.len(),
            )
        };
        if n == 0 {
            return Err(404);
        }
        Ok(self.output[..n as usize].to_vec())
    }
}
