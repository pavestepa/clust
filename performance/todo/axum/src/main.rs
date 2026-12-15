use axum::{
    body::Bytes,
    extract::{Path, State},
    http::StatusCode,
    response::{IntoResponse, Response},
    routing::get,
    Json, Router,
};
#[path = "../../domain.rs"]
mod domain;
use serde_json::json;
use std::sync::{Arc, Mutex};

type Store = Arc<Mutex<domain::Store>>;

fn error(code: StatusCode) -> Response {
    (code, Json(json!({"error":true}))).into_response()
}

async fn create(State(store): State<Store>, body: Bytes) -> Response {
    match store.lock().unwrap().create(&body) {
        Ok(todo) => (StatusCode::CREATED, Json(todo)).into_response(),
        Err(code) => error(StatusCode::from_u16(code).unwrap()),
    }
}

async fn list(State(store): State<Store>) -> Response {
    Json(store.lock().unwrap().list()).into_response()
}

async fn item(
    State(store): State<Store>,
    Path(id): Path<usize>,
    method: axum::http::Method,
    body: Bytes,
) -> Response {
    match store.lock().unwrap().item(id, method.as_str(), &body) {
        Ok(todo) => Json(todo).into_response(),
        Err(code) => error(StatusCode::from_u16(code).unwrap()),
    }
}

#[tokio::main(flavor = "current_thread")]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let app = Router::new()
        .route("/todos", get(list).post(create))
        .route("/todos/{id}", get(item).patch(item).delete(item))
        .fallback(|| async { error(StatusCode::NOT_FOUND) })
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
