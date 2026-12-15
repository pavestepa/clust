// Offline control only. Accept the exact replay grammar, without Axum or Hyper.
#[path = "../../domain.rs"]
mod domain;
use tokio::io::{self, AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader, BufWriter};

async fn replay() -> io::Result<()> {
    let batch = std::env::var_os("TODO_BATCH").is_some();
    let mut store = domain::Store::default();
    let mut input = BufReader::with_capacity(16384, io::stdin());
    let mut out = BufWriter::with_capacity(16384, io::stdout());
    let mut line = String::new();
    let mut header = String::new();
    let mut data = [0; 1024];
    loop {
        line.clear();
        if input.read_line(&mut line).await? == 0 {
            break;
        }
        let mut words = line.split_whitespace();
        let method = words.next().unwrap();
        let path = words.next().unwrap();
        let mut size = 0usize;
        loop {
            header.clear();
            if input.read_line(&mut header).await? == 0 {
                return Err(io::ErrorKind::UnexpectedEof.into());
            }
            if header == "\r\n" {
                break;
            }
            if let Some(n) = header.strip_prefix("Content-Length: ") {
                size = n.trim().parse().unwrap();
            }
        }
        let body = &mut data[..size];
        input.read_exact(body).await?;
        let result = match (method, path) {
            ("POST", "/todos") => store
                .create(body)
                .map(|row| ("201 Created", serde_json::to_vec(row).unwrap())),
            ("GET", "/todos") => Ok(("200 OK", serde_json::to_vec(&store.list()).unwrap())),
            _ => {
                let id = path.strip_prefix("/todos/").unwrap().parse().unwrap();
                store
                    .item(id, method, body)
                    .map(|value| ("200 OK", serde_json::to_vec(&value).unwrap()))
            }
        };
        let (status, payload) = result.unwrap_or_else(|code| {
            let status = match code {
                404 => "404 Not Found",
                409 => "409 Conflict",
                _ => "400 Bad Request",
            };
            (status, br#"{"error":true}"#.to_vec())
        });
        out.write_all(
            format!(
                "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n",
                payload.len()
            )
            .as_bytes(),
        )
        .await?;
        out.write_all(&payload).await?;
        if !batch {
            out.flush().await?;
        }
    }
    out.flush().await
}

fn main() -> io::Result<()> {
    tokio::runtime::Builder::new_current_thread()
        .build()?
        .block_on(replay())
}
