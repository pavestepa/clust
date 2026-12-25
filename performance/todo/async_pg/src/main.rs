mod codec;
mod db;
mod load;
#[cfg(test)]
mod pairs;
mod pg;

use axum::{
    body::{Body, Bytes},
    extract::{DefaultBodyLimit, Path, State},
    http::{header::CONTENT_TYPE, Method, Request, StatusCode},
    response::Response,
    routing::get,
    Router,
};
use codec::{Codec, Field};
use db::{Pool, Query};
use http_body_util::{BodyExt, Limited};
use hyper::{body::Incoming, server::conn::http1, service::service_fn};
use hyper_util::{rt::TokioIo, service::TowerToHyperService};
use std::{
    convert::Infallible,
    env,
    io::{self, Write},
    sync::Arc,
};
use tokio::{
    io::{AsyncRead, AsyncWrite},
    net::TcpListener,
};

#[derive(Clone)]
enum Store {
    Postgres(Arc<Pool>),
    #[cfg(test)]
    Memory(Arc<std::sync::Mutex<std::collections::HashMap<i32, codec::Row>>>),
}

impl Store {
    async fn execute(&self, id: i32, query: Query) -> io::Result<Option<codec::Row>> {
        match self {
            Self::Postgres(pool) => pool.query(id, query).await,
            #[cfg(test)]
            Self::Memory(rows) => {
                let mut rows = rows.lock().unwrap();
                match query {
                    Query::Insert(title) => {
                        assert!(rows
                            .insert(
                                id,
                                codec::Row {
                                    id,
                                    title,
                                    done: false
                                }
                            )
                            .is_none());
                    }
                    Query::Title(title) => rows.get_mut(&id).unwrap().title = title,
                    Query::Done(done) => rows.get_mut(&id).unwrap().done = done,
                    Query::Delete => return Ok(rows.remove(&id)),
                    Query::Read => {}
                }
                Ok(rows.get(&id).cloned())
            }
        }
    }
}

fn reply(status: StatusCode, json: Vec<u8>) -> Response {
    Response::builder()
        .status(status)
        .header(CONTENT_TYPE, "application/json")
        .body(Body::from(json))
        .unwrap()
}

async fn handle(store: Store, codec: Codec, method: Method, id: i32, body: Bytes) -> Response {
    let bad = || reply(StatusCode::BAD_REQUEST, codec.encode(None, false));
    if id <= 0 {
        return bad();
    }
    let query = match method {
        Method::GET if body.is_empty() => Query::Read,
        Method::DELETE if body.is_empty() => Query::Delete,
        Method::POST | Method::PATCH => match codec.decode(&body) {
            Some(Field::Title(s)) if method == Method::POST => Query::Insert(s),
            Some(Field::Title(s)) => Query::Title(s),
            Some(Field::Done(d)) if method == Method::PATCH => Query::Done(d),
            _ => return bad(),
        },
        _ => return bad(),
    };
    let row = match store.execute(id, query).await {
        Ok(row) => row,
        Err(e) => {
            eprintln!("Database query failed: {e}");
            return reply(StatusCode::INTERNAL_SERVER_ERROR, codec.encode(None, false));
        }
    };
    let status = if row.is_none() {
        StatusCode::NOT_FOUND
    } else if method == Method::POST {
        StatusCode::CREATED
    } else {
        StatusCode::OK
    };
    reply(status, codec.encode(row.as_ref(), method == Method::DELETE))
}

async fn axum_route(
    State(store): State<Store>,
    Path(id): Path<i32>,
    method: Method,
    body: Bytes,
) -> Response {
    handle(store, Codec::Rust, method, id, body).await
}

#[derive(Clone)]
enum Server {
    Axum(Router),
    Hyper(Store, Codec),
}
impl Server {
    fn new(name: &str, store: Store) -> Self {
        match name {
            "axum" => Self::Axum(
                Router::new()
                    .route(
                        "/todos/{id}",
                        get(axum_route)
                            .post(axum_route)
                            .patch(axum_route)
                            .delete(axum_route),
                    )
                    .layer(DefaultBodyLimit::max(1024))
                    .with_state(store),
            ),
            "hyper" => Self::Hyper(store, Codec::Rust),
            "coli" => Self::Hyper(store, Codec::Coli),
            "puro" => Self::Hyper(store, Codec::Puro),
            #[cfg(target_os = "macos")]
            "arm64" => Self::Hyper(store, Codec::Arm64),
            _ => panic!("Unknown variant {name}"),
        }
    }

    async fn serve(self, stream: impl AsyncRead + AsyncWrite + Unpin) -> hyper::Result<()> {
        let io = TokioIo::new(stream);
        let mut http = http1::Builder::new();
        http.auto_date_header(false);
        match self {
            Self::Axum(app) => {
                http.serve_connection(io, TowerToHyperService::new(app))
                    .await
            }
            Self::Hyper(store, codec) => {
                let service = service_fn(move |request: Request<Incoming>| {
                    let store = store.clone();
                    async move {
                        let (parts, body) = request.into_parts();
                        let id = parts
                            .uri
                            .path()
                            .strip_prefix("/todos/")
                            .and_then(|s| s.parse().ok())
                            .unwrap_or(0);
                        let response = match Limited::new(body, 1024).collect().await {
                            Ok(data) => {
                                handle(store, codec, parts.method, id, data.to_bytes()).await
                            }
                            Err(_) => reply(StatusCode::BAD_REQUEST, codec.encode(None, false)),
                        };
                        Ok::<_, Infallible>(response)
                    }
                });
                http.serve_connection(io, service).await
            }
        }
    }
}

#[tokio::main(flavor = "current_thread")]
async fn main() -> io::Result<()> {
    let mut args = env::args().skip(1);
    let command = args.next().expect("Expected load or serve");
    let mut number = || args.next().unwrap().parse::<usize>().unwrap();
    if command == "load" {
        return load::run(number() as u16, number(), number(), number()).await;
    }
    assert_eq!(command, "serve");
    let size = number();
    let pool = Pool::new(size, &env::var("TODO_DATABASE_URL").unwrap())?;
    let server = Server::new(&args.next().unwrap(), Store::Postgres(Arc::new(pool)));
    let listener = TcpListener::bind(("127.0.0.1", 0)).await?;
    println!("{}", listener.local_addr()?.port());
    io::stdout().flush()?;
    loop {
        let (stream, _) = listener.accept().await?;
        stream.set_nodelay(true)?;
        let handler = server.clone();
        tokio::spawn(async move {
            if let Err(e) = handler.serve(stream).await {
                eprintln!("HTTP error: {e}");
            }
        });
    }
}
