// Standalone HTTP/1 control. No Axum router or extractors.
mod api;
use http_body_util::{BodyExt, Full, Limited};
use hyper::{
    body::{Bytes, Incoming},
    server::conn::http1,
    service::service_fn,
    Request, Response,
};
use hyper_util::rt::TokioIo;
use std::{
    convert::Infallible,
    sync::{Arc, Mutex},
};

async fn serve(
    request: Request<Incoming>,
    store: Arc<Mutex<api::Backend>>,
) -> Result<Response<Full<Bytes>>, Infallible> {
    let (parts, body) = request.into_parts();
    let path = parts.uri.path();
    let id = path.strip_prefix("/todos/").and_then(|v| v.parse().ok());
    let (status, bytes) = match Limited::new(body, 1024).collect().await {
        Err(_) => api::error(413),
        Ok(_) if path != "/todos" && id.is_none() => api::error(404),
        Ok(data) => store
            .lock()
            .unwrap()
            .route(parts.method.as_str(), id, &data.to_bytes()),
    };
    Ok(Response::builder()
        .status(status)
        .header("content-type", "application/json")
        .body(Full::new(Bytes::from(bytes)))
        .unwrap())
}

#[tokio::main(flavor = "current_thread")]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let store = Arc::new(Mutex::new(api::Backend::default()));
    let service = service_fn(move |request| serve(request, store.clone()));
    if let Ok(port) = std::env::var("TODO_PORT") {
        let listener = tokio::net::TcpListener::bind(("127.0.0.1", port.parse::<u16>()?)).await?;
        loop {
            let (socket, _) = listener.accept().await?;
            http1::Builder::new()
                .serve_connection(TokioIo::new(socket), service.clone())
                .await?;
        }
    } else {
        let io = tokio::io::join(tokio::io::stdin(), tokio::io::stdout());
        http1::Builder::new()
            .half_close(true)
            .serve_connection(TokioIo::new(io), service)
            .await?;
        Ok(())
    }
}
