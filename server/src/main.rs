mod auth;
mod config;
mod models;
mod routes;

use axum::{
    routing::{delete, get, post},
    Router,
};
use config::AppConfig;
use sqlx::{postgres::PgPoolOptions, PgPool};
use std::sync::{
    atomic::{AtomicBool, Ordering},
    Arc,
};
use tower_http::{compression::CompressionLayer, cors::CorsLayer, trace::TraceLayer};
use tracing_subscriber::EnvFilter;

#[derive(Clone)]
pub struct AppState {
    pub config: AppConfig,
    pub pool: Option<PgPool>,
    migrated: Arc<AtomicBool>,
}

impl AppState {
    pub async fn ensure_migrated(&self, pool: &PgPool) -> Result<(), sqlx::Error> {
        if self.migrated.load(Ordering::Acquire) {
            return Ok(());
        }
        let sql = include_str!("../migrations/001_init.sql");
        for stmt in sql.split(';') {
            let trimmed = stmt.trim();
            if !trimmed.is_empty() {
                sqlx::query(trimmed).execute(pool).await?;
            }
        }
        self.migrated.store(true, Ordering::Release);
        Ok(())
    }
}

pub fn build_router(state: AppState) -> Router {
    Router::new()
        .route("/health", get(routes::health::health))
        .route("/api/v1/auth/register", post(routes::auth::register))
        .route("/api/v1/auth/login", post(routes::auth::login))
        .route("/api/v1/auth/refresh", post(routes::auth::refresh))
        .route("/api/v1/auth/me", get(routes::auth::me))
        .route("/api/v1/devices/:id", delete(routes::auth::delete_device))
        .route("/api/v1/sync/delta", post(routes::sync::delta_sync))
        .layer(CompressionLayer::new())
        .layer(CorsLayer::permissive())
        .layer(TraceLayer::new_for_http())
        .with_state(state)
}

#[tokio::main]
async fn main() {
    tracing_subscriber::fmt()
        .with_env_filter(
            EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| EnvFilter::new("sona_server=info,tower_http=info")),
        )
        .init();

    let config = AppConfig::from_env();
    // connect_lazy avoids waking Neon PostgreSQL until an actual API call arrives.
    let pool = config.database_url.as_deref().and_then(|url| {
        PgPoolOptions::new()
            .max_connections(5)
            .connect_lazy(url)
            .map_err(|e| tracing::warn!("Invalid DATABASE_URL: {e}"))
            .ok()
    });

    let addr = format!("0.0.0.0:{}", config.port);
    let state = AppState {
        config,
        pool,
        migrated: Arc::new(AtomicBool::new(false)),
    };

    tracing::info!("sona-sync listening on {addr}");
    let listener = tokio::net::TcpListener::bind(&addr).await.unwrap();
    axum::serve(listener, build_router(state)).await.unwrap();
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::auth::{create_jwt, hash_password, verify_jwt, verify_password};
    use crate::models::should_apply_lww;
    use chrono::{Duration, Utc};
    use uuid::Uuid;

    #[test]
    fn password_hash_and_verify() {
        let hash = hash_password("studio-secret-pass").unwrap();
        assert!(verify_password("studio-secret-pass", &hash));
        assert!(!verify_password("wrong-pass", &hash));
    }

    #[test]
    fn jwt_roundtrip() {
        let id = Uuid::new_v4();
        let secret = "test-secret-key-at-least-32-chars-long";
        let token = create_jwt(id, "user@sona.dev", secret, 24).unwrap();
        let claims = verify_jwt(&token, secret).unwrap();
        assert_eq!(claims.sub, id.to_string());
        assert_eq!(claims.email, "user@sona.dev");
        assert!(verify_jwt(&token, "wrong-secret").is_err());
    }

    #[test]
    fn lww_merge_semantics() {
        let t1 = Utc::now();
        let t2 = t1 + Duration::seconds(5);
        assert!(should_apply_lww(t1, None));
        assert!(should_apply_lww(t2, Some(t1)));
        assert!(should_apply_lww(t1, Some(t1)));
        assert!(!should_apply_lww(t1, Some(t2)));
    }

    #[tokio::test]
    async fn health_endpoint_is_ok_without_db() {
        let (status, axum::Json(body)) = routes::health::health().await;
        assert_eq!(status, axum::http::StatusCode::OK);
        assert_eq!(body["status"], "ok");
        assert_eq!(body["service"], "sona-sync");
    }

    #[test]
    fn auth_requests_deserialize_optional_device_id() {
        let dev = Uuid::new_v4();
        let reg_json = serde_json::json!({
            "email": "a@b.dev",
            "display_name": "A",
            "password": "secret",
            "device_id": dev,
            "platform": "Linux",
            "device_name": "Sona Linux"
        });
        let reg: models::RegisterRequest = serde_json::from_value(reg_json).unwrap();
        assert_eq!(reg.device_id, Some(dev));

        let login_json = serde_json::json!({
            "email": "a@b.dev",
            "password": "secret"
        });
        let login: models::LoginRequest = serde_json::from_value(login_json).unwrap();
        assert!(login.device_id.is_none());
    }
}
