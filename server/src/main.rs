mod auth;
mod config;
mod models;
mod routes;

use axum::{
    extract::{Request, State},
    http::{header, HeaderValue, StatusCode},
    middleware::{self, Next},
    response::{IntoResponse, Response},
    routing::{delete, get, post},
    Json, Router,
};
use config::AppConfig;
use serde_json::json;
use sqlx::{postgres::PgPoolOptions, PgPool};
use std::{
    collections::HashMap,
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Mutex,
    },
    time::{Duration as StdDuration, Instant},
};
use tower_http::{compression::CompressionLayer, cors::CorsLayer, trace::TraceLayer};
use tracing_subscriber::EnvFilter;

pub const AUTH_RATE_LIMIT_MAX: u32 = 20;
pub const AUTH_RATE_LIMIT_WINDOW: StdDuration = StdDuration::from_secs(300);

#[derive(Clone, Default)]
pub struct AuthRateLimiter {
    buckets: Arc<Mutex<HashMap<String, (u32, Instant)>>>,
}

impl AuthRateLimiter {
    pub fn check(&self, key: &str) -> Result<(), u64> {
        let now = Instant::now();
        let mut map = self.buckets.lock().unwrap_or_else(|e| e.into_inner());
        let entry = map.entry(key.to_string()).or_insert((0, now));
        if now.duration_since(entry.1) >= AUTH_RATE_LIMIT_WINDOW {
            *entry = (1, now);
            return Ok(());
        }
        if entry.0 >= AUTH_RATE_LIMIT_MAX {
            let elapsed = now.duration_since(entry.1);
            let retry_after = AUTH_RATE_LIMIT_WINDOW
                .saturating_sub(elapsed)
                .as_secs()
                .max(1);
            return Err(retry_after);
        }
        entry.0 += 1;
        Ok(())
    }
}

async fn auth_rate_limit_middleware(
    State(state): State<AppState>,
    req: Request,
    next: Next,
) -> Response {
    let ip = req
        .headers()
        .get("cf-connecting-ip")
        .and_then(|v| v.to_str().ok())
        .or_else(|| {
            req.headers()
                .get("x-forwarded-for")
                .and_then(|v| v.to_str().ok())
                .and_then(|s| s.split(',').next())
        })
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("unknown");

    if let Err(retry_after) = state.rate_limiter.check(&format!("auth:{ip}")) {
        let mut resp = (
            StatusCode::TOO_MANY_REQUESTS,
            Json(json!({ "error": "Too many authentication requests. Please retry later." })),
        )
            .into_response();
        if let Ok(val) = HeaderValue::from_str(&retry_after.to_string()) {
            resp.headers_mut().insert(header::RETRY_AFTER, val);
        }
        return resp;
    }

    next.run(req).await
}

#[derive(Clone)]
pub struct AppState {
    pub config: AppConfig,
    pub pool: Option<PgPool>,
    pub rate_limiter: AuthRateLimiter,
    migrated: Arc<AtomicBool>,
}

impl AppState {
    pub async fn ensure_migrated(&self, pool: &PgPool) -> Result<(), sqlx::Error> {
        if self.migrated.load(Ordering::Acquire) {
            return Ok(());
        }
        let migrations = [
            include_str!("../migrations/001_init.sql"),
            include_str!("../migrations/002_track_metadata.sql"),
            include_str!("../migrations/003_library_tracks.sql"),
        ];
        for sql in migrations {
            for stmt in sql.split(';') {
                let trimmed = stmt.trim();
                if !trimmed.is_empty() {
                    sqlx::query(trimmed).execute(pool).await?;
                }
            }
        }
        self.migrated.store(true, Ordering::Release);
        Ok(())
    }
}

pub fn build_router(state: AppState) -> Router {
    let auth_routes = Router::new()
        .route("/api/v1/auth/register", post(routes::auth::register))
        .route("/api/v1/auth/login", post(routes::auth::login))
        .route("/api/v1/auth/refresh", post(routes::auth::refresh))
        .route("/api/v1/auth/me", get(routes::auth::me))
        .route_layer(middleware::from_fn_with_state(
            state.clone(),
            auth_rate_limit_middleware,
        ));

    Router::new()
        .route("/health", get(routes::health::health))
        .merge(auth_routes)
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
        rate_limiter: AuthRateLimiter::default(),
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
        let dev = Uuid::new_v4();
        let secret = "test-secret-key-at-least-32-chars-long";
        let token = create_jwt(id, "user@sona.dev", Some(dev), secret, 24).unwrap();
        let claims = verify_jwt(&token, secret).unwrap();
        assert_eq!(claims.sub, id.to_string());
        assert_eq!(claims.email, "user@sona.dev");
        assert_eq!(claims.did.as_deref(), Some(dev.to_string().as_str()));
        assert!(verify_jwt(&token, "wrong-secret").is_err());
    }

    #[test]
    fn release_requires_jwt_secret() {
        assert!(AppConfig::resolve_jwt_secret(None, true).is_err());
        assert!(AppConfig::resolve_jwt_secret(Some("   ".to_string()), true).is_err());
        assert_eq!(
            AppConfig::resolve_jwt_secret(Some("prod-secret".to_string()), true).unwrap(),
            "prod-secret"
        );
        assert!(AppConfig::resolve_jwt_secret(None, false).is_ok());
    }

    #[test]
    fn rate_limiter_blocks_after_limit() {
        let limiter = AuthRateLimiter::default();
        for _ in 0..AUTH_RATE_LIMIT_MAX {
            assert!(limiter.check("auth:127.0.0.1").is_ok());
        }
        assert!(limiter.check("auth:127.0.0.1").is_err());
        // Different IP is unaffected
        assert!(limiter.check("auth:10.0.0.2").is_ok());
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

    #[test]
    fn sync_metadata_defaults_for_legacy_payloads() {
        let now = Utc::now().to_rfc3339();
        let pt: models::SyncPlaylistTrack = serde_json::from_value(serde_json::json!({
            "playlist_id": "pl_1",
            "track_id": "yt_abc",
            "position": 0,
            "updated_at": now,
            "deleted_at": null
        }))
        .unwrap();
        assert_eq!(pt.source_type, "online");
        assert_eq!(pt.format, "OPUS");
        assert_eq!(pt.title, "");

        let ph: models::SyncPlayHistory = serde_json::from_value(serde_json::json!({
            "id": "h_1",
            "track_id": "yt_abc",
            "played_at": now,
            "position_ms": 12000,
            "updated_at": now,
            "deleted_at": null
        }))
        .unwrap();
        assert_eq!(ph.source_type, "online");
        assert_eq!(ph.format, "OPUS");
    }

    #[test]
    fn library_tracks_migration_is_embedded() {
        let sql = include_str!("../migrations/003_library_tracks.sql");
        assert!(sql.contains("CREATE TABLE IF NOT EXISTS library_tracks"));
    }
}
