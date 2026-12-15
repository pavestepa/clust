use axum::{
    body::Bytes,
    extract::{Path, State},
    http::StatusCode,
    response::{IntoResponse, Response},
    routing::get,
    Router,
};
mod api;
use std::sync::{Arc, Mutex};
type Store = Arc<Mutex<api::Backend>>;

fn reply((code, body): (u16, Vec<u8>)) -> Response {
    (
        StatusCode::from_u16(code).unwrap(),
        [("content-type", "application/json")],
        body,
    )
        .into_response()
}

async fn collection(
    State(store): State<Store>,
    method: axum::http::Method,
    body: Bytes,
) -> Response {
    reply(store.lock().unwrap().route(method.as_str(), None, &body))
}

async fn item(
    State(store): State<Store>,
    Path(id): Path<usize>,
    method: axum::http::Method,
    body: Bytes,
) -> Response {
    reply(
        store
            .lock()
            .unwrap()
            .route(method.as_str(), Some(id), &body),
    )
}

#[tokio::main(flavor = "current_thread")]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let app = Router::new()
        .route("/todos", get(collection).post(collection))
        .route("/todos/{id}", get(item).patch(item).delete(item))
        .fallback(|| async { reply(api::error(404)) })
        .layer(axum::extract::DefaultBodyLimit::max(1024))
        .with_state(Store::default());
    if let Ok(port) = std::env::var("TODO_PORT") {
        let listener = tokio::net::TcpListener::bind(("127.0.0.1", port.parse::<u16>()?)).await?;
        axum::serve(listener, app).await?;
    } else {
        let io = tokio::io::join(tokio::io::stdin(), tokio::io::stdout());
        hyper::server::conn::http1::Builder::new()
            .half_close(true)
            .serve_connection(
                hyper_util::rt::TokioIo::new(io),
                hyper_util::service::TowerToHyperService::new(app),
            )
            .await?;
    }
    Ok(())
}
