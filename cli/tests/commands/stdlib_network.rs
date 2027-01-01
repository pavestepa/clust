use super::stdlib::{exercise, programs};
use super::*;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpStream;
use std::process::{Child, Stdio};
use std::sync::mpsc;
use std::thread;
use std::time::{Duration, Instant};

const WAIT: Duration = Duration::from_secs(8);

#[test]
fn json_url_and_http_framing() {
    exercise(include_str!("../fixtures/stdlib/documents.cl"), b"");
}

fn app(project: &Project) -> Command {
    let mut cmd = Command::new(project.0.join("app"));
    cmd.current_dir(&project.0);
    cmd
}

fn success(output: Output) {
    assert!(
        output.status.success(),
        "{:?}: {}",
        output.status,
        String::from_utf8_lossy(&output.stderr)
    );
    assert!(output.stdout.is_empty());
}

#[test]
fn tcp_udp_dns_unix_timeouts_and_cancellation() {
    programs(include_str!("../fixtures/stdlib/network.cl"), |p| {
        success(app(p).output().unwrap());
        for path in ["test-stream.sock", "sender.sock", "receiver.sock"] {
            assert!(!p.0.join(path).exists(), "leftover socket {path}");
        }
    });
}

#[test]
fn streaming_client_and_server_verify_tls_identity() {
    let openssl3 = Command::new("pkg-config")
        .args(["--atleast-version=3.0", "openssl"])
        .status()
        .is_ok_and(|status| status.success());
    programs(include_str!("../fixtures/stdlib/http_stream.cl"), |p| {
        success(app(p).output().unwrap());
        if !openssl3 {
            eprintln!("Skipping the HTTPS exchange without OpenSSL 3 development files");
            return;
        }
        // Generate a short-lived local trust anchor. Only the DNS name is valid.
        fs::write(
            p.0.join("cert.cnf"),
            "[req]\ndistinguished_name=subject\nx509_extensions=ext\nprompt=no\n\
             [subject]\nCN=localhost\n[ext]\nsubjectAltName=DNS:localhost\n\
             basicConstraints=critical,CA:TRUE\n",
        )
        .unwrap();
        success(
            Command::new("openssl")
                .current_dir(&p.0)
                .args([
                    "req", "-x509", "-nodes", "-days", "1", "-newkey", "rsa:2048", "-config",
                    "cert.cnf", "-keyout", "key.pem", "-out", "cert.pem",
                ])
                .output()
                .unwrap(),
        );
        success(app(p).arg("tls").output().unwrap());
    });
}

struct Server(Child);

impl Drop for Server {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

impl Server {
    fn start(p: &Project) -> (Self, u16) {
        let mut server = Server(
            app(p)
                .arg("--allow-shutdown")
                .stdout(Stdio::piped())
                .spawn()
                .unwrap(),
        );
        let stdout = server.0.stdout.take().unwrap();
        let (send, receive) = mpsc::channel();
        thread::spawn(move || {
            let _ = send.send(BufReader::new(stdout).lines().next());
        });
        let port = receive
            .recv_timeout(WAIT)
            .unwrap()
            .unwrap()
            .unwrap()
            .parse()
            .unwrap();
        (server, port)
    }

    fn wait(&mut self) {
        let start = Instant::now();
        loop {
            if let Some(status) = self.0.try_wait().unwrap() {
                assert!(status.success(), "{status}");
                return;
            }
            assert!(start.elapsed() < WAIT, "shutdown did not drain");
            thread::sleep(Duration::from_millis(10));
        }
    }
}

fn send(port: u16, request: &str) -> TcpStream {
    let mut stream = TcpStream::connect(("127.0.0.1", port)).unwrap();
    stream.set_read_timeout(Some(WAIT)).unwrap();
    stream.set_write_timeout(Some(WAIT)).unwrap();
    stream.write_all(request.as_bytes()).unwrap();
    stream
}

fn response(mut stream: TcpStream, status: u16) -> String {
    let mut data = String::new();
    stream.read_to_string(&mut data).unwrap();
    assert!(data.starts_with(&format!("HTTP/1.1 {status} ")), "{data:?}");
    let (header, body) = data.split_once("\r\n\r\n").unwrap();
    assert!(header.contains("Connection: close"));
    if status == 204 {
        assert!(!header.contains("Content-Length"));
    }
    if !body.is_empty() {
        assert!(header.contains("Content-Type: application/json"));
        assert!(header.contains(&format!("Content-Length: {}", body.len())));
    }
    body.to_string()
}

fn pending_put(port: u16) -> TcpStream {
    let mut stream = send(port, "PUT /counter HTTP/1.1\r\nHost: localhost\r\nContent-Length: 12\r\nExpect: 100-continue\r\n\r\n");
    let mut interim = [0; 25];
    stream.read_exact(&mut interim).unwrap();
    assert_eq!(&interim, b"HTTP/1.1 100 Continue\r\n\r\n");
    stream
}

#[test]
fn rest_api_serves_overlapping_requests_and_drains_in_flight_work() {
    programs(include_str!("../../../examples/rest_api/server.cl"), |p| {
        let (mut server, port) = Server::start(p);
        let get = || {
            response(
                send(port, "GET /counter HTTP/1.1\r\nHost: localhost\r\n\r\n"),
                200,
            )
        };
        let mut first = pending_put(port);
        assert_eq!(get(), r#"{"value":0}"#);
        first.write_all(br#"{"value":42}"#).unwrap();
        assert_eq!(response(first, 200), r#"{"value":42}"#);
        assert_eq!(get(), r#"{"value":42}"#);
        assert_eq!(
            response(
                send(port, "HEAD /counter HTTP/1.1\r\nHost: localhost\r\n\r\n"),
                200
            ),
            ""
        );
        let put = |body: &str, status| {
            let req = format!("PUT /counter HTTP/1.1\r\nHost: localhost\r\n{body}");
            response(send(port, &req), status)
        };
        put("Content-Length: 2\r\n\r\n[]", 400);
        put("Content-Length: 65537\r\n\r\n", 413);
        put(
            "Transfer-Encoding: chunked\r\nContent-Length: 1\r\n\r\n",
            400,
        );
        put("Transfer-Encoding: chunked\r\n\r\nZ\r\n", 400);
        put(
            "Transfer-Encoding: chunked\r\n\r\n0\r\nHost: bad\r\n\r\n",
            400,
        );
        assert_eq!(get(), r#"{"value":42}"#);
        let chunked = "Transfer-Encoding: chunked\r\n\r\n9;a=b\r\n{\"value\":\r\n2\r\n3}\r\n0\r\nX-End: ok\r\n\r\n";
        assert_eq!(put(chunked, 200), r#"{"value":3}"#);
        response(
            send(port, "DELETE /counter HTTP/1.1\r\nHost: localhost\r\n\r\n"),
            204,
        );
        assert_eq!(get(), r#"{"value":0}"#);
        response(send(port, "GET /"), 408);
        let mut last = pending_put(port);
        response(
            send(port, "POST /shutdown HTTP/1.1\r\nHost: localhost\r\n\r\n"),
            204,
        );
        last.write_all(br#"{"value":99}"#).unwrap();
        assert_eq!(response(last, 200), r#"{"value":99}"#);
        server.wait();
    });
}
