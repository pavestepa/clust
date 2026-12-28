use serde_json::json;
use std::{io, sync::Arc, time::Instant};
use tokio::{
    io::{AsyncBufReadExt, AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt, BufReader},
    net::TcpStream,
    sync::Semaphore,
    task::JoinSet,
};

struct Step {
    request: Vec<u8>,
    status: u16,
    expected: Vec<u8>,
}

fn workload(id: usize) -> Vec<Step> {
    let first = format!("Task \"A\" 🌍 {id}{}", "x".repeat(id % 80));
    let last = format!("Updated \\ {id}\nnext line");
    let row = |title: &str, done: bool| json!({"title":title,"id":id,"done":done});
    let mut steps = Vec::new();
    let mut add = |method: &str, body: String, status, expected: serde_json::Value| {
        let request = format!("{method} /todos/{id} HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{body}", body.len()).into_bytes();
        // Keep the oracle independent from the production Row serializer.
        let expected = if let Some(title) = expected.get("title") {
            format!(
                "{{\"id\":{id},\"title\":{title},\"done\":{}}}",
                expected["done"]
            )
        } else {
            expected.to_string()
        };
        steps.push(Step {
            request,
            status,
            expected: expected.into_bytes(),
        });
    };
    add(
        "POST",
        json!({"title":first}).to_string(),
        201,
        row(&first, false),
    );
    add("GET", String::new(), 200, row(&first, false));
    add(
        "PATCH",
        json!({"done":true}).to_string(),
        200,
        row(&first, true),
    );
    add(
        "PATCH",
        json!({"title":last}).to_string(),
        200,
        row(&last, true),
    );
    add("GET", String::new(), 200, row(&last, true));
    add("DELETE", String::new(), 200, json!(null));
    add("GET", String::new(), 404, json!({"error":true}));
    steps
}

// Independent, non-HTTP control. Vary both length and alignment and
// compute the expected little-endian reply without invoking Clust.
#[cfg(test)]
fn records(id: usize) -> Vec<Step> {
    let sizes = [0, 7, 16, 29, 63, 128, 511];
    #[cfg(feature = "record-client")]
    let sizes = match std::env::var("TODO_RECORD_BYTES") {
        Ok(value) => {
            let n = value.parse::<usize>().unwrap();
            assert!(n <= 1020);
            [n; 7]
        }
        Err(_) => sizes,
    };
    sizes
        .into_iter()
        .map(|n| {
            let mut request: Vec<_> = (0..n).map(|i| ((i * 13 + id) % 251) as u8).collect();
            let sum: u64 = request
                .iter()
                .enumerate()
                .map(|(i, b)| (i as u64 + 1) * u64::from(*b))
                .sum();
            request.extend_from_slice(&[255, 254, 253, 252]);
            Step {
                request,
                expected: sum.to_le_bytes().to_vec(),
                status: 0,
            }
        })
        .collect()
}

struct Client<T> {
    stream: BufReader<T>,
    steps: Vec<Step>,
    line: String,
    body: Vec<u8>,
}

impl<T: AsyncRead + AsyncWrite + Unpin> Client<T> {
    fn new(stream: T, id: usize) -> Self {
        Self {
            stream: BufReader::new(stream),
            steps: workload(id),
            line: String::new(),
            body: Vec::new(),
        }
    }

    async fn cycle(&mut self, times: &mut Vec<u64>) -> io::Result<()> {
        for step in &self.steps {
            let start = Instant::now();
            self.stream.get_mut().write_all(&step.request).await?;
            #[cfg(all(test, feature = "record-client"))]
            if step.status == u16::MAX {
                let mut replies = [0; 56];
                self.stream.read_exact(&mut replies).await?;
                assert_eq!(replies.as_slice(), step.expected);
                // Each of the seven requests completes by this batch latency.
                times.extend([start.elapsed().as_nanos() as u64; 7]);
                continue;
            }
            #[cfg(test)]
            if step.status == 0 {
                let mut reply = [0; 8];
                self.stream.read_exact(&mut reply).await?;
                times.push(start.elapsed().as_nanos() as u64);
                assert_eq!(reply.as_slice(), step.expected);
                continue;
            }
            self.line.clear();
            self.stream.read_line(&mut self.line).await?;
            let status = self
                .line
                .split_whitespace()
                .nth(1)
                .and_then(|s| s.parse::<u16>().ok());
            let mut size = None;
            let mut json = false;
            loop {
                self.line.clear();
                if self.stream.read_line(&mut self.line).await? == 0 {
                    return Err(io::Error::other("HTTP connection closed"));
                }
                if self.line == "\r\n" {
                    break;
                }
                if let Some((key, value)) = self.line.split_once(':') {
                    if key.eq_ignore_ascii_case("content-length") {
                        size = value.trim().parse::<usize>().ok();
                    }
                    if key.eq_ignore_ascii_case("content-type") {
                        json = value.trim() == "application/json";
                    }
                }
            }
            let n = size
                .filter(|&n| n <= 2048)
                .ok_or_else(|| io::Error::other("Invalid Content-Length"))?;
            self.body.resize(n, 0);
            self.stream.read_exact(&mut self.body).await?;
            times.push(start.elapsed().as_nanos() as u64);
            if status != Some(step.status) || !json || self.body != step.expected {
                return Err(io::Error::other(format!(
                    "Expected {} {}, got {:?} {}",
                    step.status,
                    String::from_utf8_lossy(&step.expected),
                    status,
                    String::from_utf8_lossy(&self.body)
                )));
            }
        }
        Ok(())
    }
}

pub async fn run(port: u16, connections: usize, cycles: usize, warmup: usize) -> io::Result<()> {
    assert!(cycles >= connections && cycles.is_multiple_of(connections));
    // Limit the simultaneous handshakes, never the number of open streams.
    let ramp = Arc::new(Semaphore::new(32));
    let mut ready = JoinSet::new();
    for id in 1..=connections {
        let ramp = ramp.clone();
        ready.spawn(async move {
            let permit = ramp.acquire().await.unwrap();
            let socket = TcpStream::connect(("127.0.0.1", port)).await?;
            socket.set_nodelay(true)?;
            drop(permit);
            let mut client = Client::new(socket, id);
            for _ in 0..warmup {
                client.cycle(&mut Vec::new()).await?;
            }
            Ok::<_, io::Error>((id, client))
        });
    }
    let mut clients = Vec::new();
    while let Some(task) = ready.join_next().await {
        clients.push(task??);
    }
    let result = measure(clients, cycles).await?;
    println!("{result}");
    Ok(())
}

async fn measure<T: AsyncRead + AsyncWrite + Unpin + Send + 'static>(
    mut clients: Vec<(usize, Client<T>)>,
    cycles: usize,
) -> io::Result<serde_json::Value> {
    let connections = clients.len();
    measure_active(&mut clients, connections, cycles).await
}

// Retain the same server and connected streams across successive load levels.
// Idle clients have no request in flight. All transitions are between cycles.
async fn measure_active<T: AsyncRead + AsyncWrite + Unpin + Send + 'static>(
    clients: &mut Vec<(usize, Client<T>)>,
    connections: usize,
    cycles: usize,
) -> io::Result<serde_json::Value> {
    assert!((1..=clients.len()).contains(&connections));
    assert!(cycles > 0 && cycles.is_multiple_of(connections));
    clients.sort_unstable_by_key(|x| x.0);
    let per_client = cycles / connections;
    let mut measured = JoinSet::new();
    for (id, mut client) in clients.drain(..connections) {
        let mut times = Vec::with_capacity(per_client * client.steps.len());
        measured.spawn(async move {
            for _ in 0..per_client {
                client.cycle(&mut times).await?;
            }
            Ok::<_, io::Error>((id, times, Instant::now(), client))
        });
    }
    // A current-thread executor cannot poll the spawned tasks until we yield.
    let start = Instant::now();
    let mut finished = Vec::new();
    while let Some(task) = measured.join_next().await {
        finished.push(task??);
    }
    let elapsed = finished
        .iter()
        .map(|x| x.2)
        .max()
        .unwrap()
        .duration_since(start);
    // The test-only GET trace leaves one seeded row per connection.
    // Check deletion after the clock stops, before the streams close.
    #[cfg(test)]
    if std::env::var_os("TODO_PAIR_READS").is_some() {
        for (id, _, _, client) in &mut finished {
            client.steps = vec![workload(*id).remove(5)];
            client.cycle(&mut Vec::new()).await?;
        }
    }
    finished.sort_unstable_by_key(|x| x.0);
    let latencies: Vec<_> = finished
        .into_iter()
        .map(|(id, times, _, client)| {
            clients.push((id, client));
            times
        })
        .collect();
    Ok(json!({"elapsed_ns":elapsed.as_nanos() as u64, "ns_by_connection":latencies}))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{Server, Store};

    #[tokio::test]
    #[ignore = "requires inherited sockets from socket_bench.py"]
    async fn socket_server() {
        let store = match crate::pairs::database() {
            Some((dsn, size)) => Store::Postgres(Arc::new(crate::Pool::new(size, &dsn).unwrap())),
            None => Store::Memory(Default::default()),
        };
        let server = Server::new(&std::env::var("TODO_PAIR_VARIANT").unwrap(), store.clone());
        let mut tasks = JoinSet::new();
        for socket in crate::pairs::streams() {
            let service = server.clone();
            tasks.spawn(async move {
                if std::env::var_os("TODO_PAIR_TCP").is_some() {
                    service.serve(tcp(socket)).await.unwrap()
                } else {
                    service.serve(unix(socket)).await.unwrap()
                }
            });
        }
        while let Some(task) = tasks.join_next().await {
            task.unwrap();
        }
        if let Store::Memory(rows) = store {
            assert!(rows.lock().unwrap().is_empty());
        }
    }

    #[tokio::test]
    #[ignore = "requires inherited sockets from socket_bench.py"]
    async fn socket_client() {
        if std::env::var_os("TODO_PAIR_TCP").is_some() {
            drive(tcp).await;
        } else {
            drive(unix).await;
        }
    }

    fn tcp(fd: std::os::fd::OwnedFd) -> TcpStream {
        let stream = std::net::TcpStream::from(fd);
        stream.set_nonblocking(true).unwrap();
        TcpStream::from_std(stream).unwrap()
    }

    fn unix(fd: std::os::fd::OwnedFd) -> tokio::net::UnixStream {
        let stream = std::os::unix::net::UnixStream::from(fd);
        stream.set_nonblocking(true).unwrap();
        tokio::net::UnixStream::from_std(stream).unwrap()
    }

    async fn drive<T: AsyncRead + AsyncWrite + Unpin + Send + 'static>(
        convert: fn(std::os::fd::OwnedFd) -> T,
    ) {
        let cycles: usize = std::env::var("TODO_PAIR_CYCLES").unwrap().parse().unwrap();
        let reads = std::env::var_os("TODO_PAIR_READS").is_some();
        let binary = std::env::var_os("TODO_PAIR_RECORDS").is_some();
        assert!(!(binary && reads));
        let sockets = crate::pairs::streams();
        assert!(cycles > 0 && cycles.is_multiple_of(sockets.len()));
        let mut warm = JoinSet::new();
        for (i, socket) in sockets.into_iter().enumerate() {
            let stream = convert(socket);
            warm.spawn(async move {
                let mut client = Client::new(stream, i + 1);
                if binary {
                    client.steps = records(i + 1);
                    #[cfg(feature = "record-client")]
                    if std::env::var_os("TODO_RECORD_BATCH").is_some() {
                        client.steps = vec![Step {
                            request: client
                                .steps
                                .iter()
                                .flat_map(|s| s.request.iter().copied())
                                .collect(),
                            expected: client
                                .steps
                                .iter()
                                .flat_map(|s| s.expected.iter().copied())
                                .collect(),
                            status: u16::MAX,
                        }];
                    }
                }
                if reads {
                    // Seed one row and verify a successful GET before timing.
                    client.steps.truncate(2);
                }
                client.cycle(&mut Vec::new()).await.unwrap();
                if reads {
                    client.steps.remove(0);
                }
                (i + 1, client)
            });
        }
        let mut clients = Vec::new();
        while let Some(task) = warm.join_next().await {
            clients.push(task.unwrap());
        }
        if let Ok(plan) = std::env::var("TODO_PAIR_RAMP") {
            assert!(!reads);
            let phases: Vec<(usize, usize)> = serde_json::from_str(&plan).unwrap();
            assert_eq!(phases.iter().map(|p| p.1).sum::<usize>(), cycles);
            let mut samples = Vec::new();
            for (active, work) in phases {
                samples.push(measure_active(&mut clients, active, work).await.unwrap());
            }
            println!("SOCKET_SAMPLE {}", json!(samples));
            return;
        }
        // Keep the request count equal to the seven-operation CRUD trace.
        let result = measure(clients, if reads { 7 * cycles } else { cycles })
            .await
            .unwrap();
        println!("SOCKET_SAMPLE {result}");
    }

    #[tokio::test]
    async fn concurrent_keep_alive_crud() {
        for name in [
            "coli",
            "puro",
            #[cfg(target_os = "macos")]
            "arm64",
            "axum",
            "hyper",
        ] {
            let store = Store::Memory(Default::default());
            let server = Server::new(name, store.clone());
            let mut tasks = JoinSet::new();
            let mut clients = Vec::new();
            for id in 1..=1024 {
                let (client, socket) = tokio::io::duplex(128);
                let service = server.clone();
                tasks.spawn(async move { service.serve(socket).await.unwrap() });
                clients.push((id, Client::new(client, id)));
            }
            let sample = measure(clients, 2048).await.unwrap();
            let latencies = sample["ns_by_connection"].as_array().unwrap();
            assert_eq!(latencies.len(), 1024);
            assert!(latencies.iter().all(|v| v.as_array().unwrap().len() == 14));
            while let Some(task) = tasks.join_next().await {
                task.unwrap();
            }
            let Store::Memory(rows) = store else {
                unreachable!()
            };
            assert!(rows.lock().unwrap().is_empty());
        }
    }
}
