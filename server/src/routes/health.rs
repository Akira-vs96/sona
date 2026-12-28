use axum::{http::StatusCode, Json};
use serde_json::{json, Value};

/// Zero-DB health endpoint so Neon PostgreSQL stays sleeping while idle on free tier.
pub async fn health() -> (StatusCode, Json<Value>) {
    (
        StatusCode::OK,
        Json(json!({
            "status": "ok",
            "service": "sona-sync",
            "version": env!("CARGO_PKG_VERSION"),
        })),
    )
}
