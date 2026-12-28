use axum::{
    extract::State,
    http::{HeaderMap, StatusCode},
    Json,
};
use chrono::{DateTime, Utc};
use serde_json::{json, Value};
use sqlx::Row;
use uuid::Uuid;

use crate::{
    auth::{create_jwt, extract_bearer_user_id, hash_password, verify_password},
    models::{AuthResponse, DevicePublic, LoginRequest, MeResponse, RegisterRequest, UserPublic},
    AppState,
};

fn err_response(status: StatusCode, msg: &str) -> (StatusCode, Json<Value>) {
    (status, Json(json!({ "error": msg })))
}

async fn ensure_db(state: &AppState) -> Result<&sqlx::PgPool, (StatusCode, Json<Value>)> {
    let pool = state.pool.as_ref().ok_or_else(|| {
        err_response(
            StatusCode::SERVICE_UNAVAILABLE,
            "DATABASE_URL is not configured on this server",
        )
    })?;
    state.ensure_migrated(pool).await.map_err(|e| {
        tracing::error!("Migration failed: {e}");
        err_response(StatusCode::INTERNAL_SERVER_ERROR, "Database initialization failed")
    })?;
    Ok(pool)
}

pub async fn fetch_devices(pool: &sqlx::PgPool, user_id: Uuid) -> Result<Vec<DevicePublic>, sqlx::Error> {
    let rows = sqlx::query(
        "SELECT id, platform, device_name, last_seen_at FROM devices WHERE user_id = $1 ORDER BY last_seen_at DESC",
    )
    .bind(user_id)
    .fetch_all(pool)
    .await?;

    Ok(rows
        .into_iter()
        .map(|r| DevicePublic {
            id: r.get("id"),
            platform: r.get("platform"),
            device_name: r.get("device_name"),
            last_seen_at: r.get("last_seen_at"),
        })
        .collect())
}

pub async fn register(
    State(state): State<AppState>,
    Json(req): Json<RegisterRequest>,
) -> Result<(StatusCode, Json<AuthResponse>), (StatusCode, Json<Value>)> {
    let pool = ensure_db(&state).await?;
    let email = req.email.trim().to_lowercase();
    if email.is_empty() || !email.contains('@') || req.password.len() < 6 {
        return Err(err_response(
            StatusCode::BAD_REQUEST,
            "Valid email and password (6+ chars) are required",
        ));
    }

    let password_hash = hash_password(&req.password)
        .map_err(|_| err_response(StatusCode::INTERNAL_SERVER_ERROR, "Failed to hash password"))?;
    let user_id = Uuid::new_v4();
    let display_name = if req.display_name.trim().is_empty() {
        email.split('@').next().unwrap_or("Listener").to_string()
    } else {
        req.display_name.trim().to_string()
    };

    let row = sqlx::query(
        "INSERT INTO users (id, email, display_name, password_hash) VALUES ($1, $2, $3, $4) RETURNING created_at",
    )
    .bind(user_id)
    .bind(&email)
    .bind(&display_name)
    .bind(&password_hash)
    .fetch_one(pool)
    .await
    .map_err(|e| {
        if e.to_string().contains("duplicate key") || e.to_string().contains("unique") {
            err_response(StatusCode::CONFLICT, "Email already registered")
        } else {
            tracing::error!("Register DB error: {e}");
            err_response(StatusCode::INTERNAL_SERVER_ERROR, "Database error")
        }
    })?;

    let created_at: DateTime<Utc> = row.get("created_at");
    let device_id = Uuid::new_v4();
    let platform = req.platform.unwrap_or_else(|| "unknown".to_string());
    let device_name = req.device_name.unwrap_or_else(|| format!("Sona {platform}"));

    let _ = sqlx::query(
        "INSERT INTO devices (id, user_id, platform, device_name, last_seen_at) VALUES ($1, $2, $3, $4, now())",
    )
    .bind(device_id)
    .bind(user_id)
    .bind(&platform)
    .bind(&device_name)
    .execute(pool)
    .await;

    let token = create_jwt(user_id, &email, &state.config.jwt_secret, state.config.jwt_ttl_hours)
        .map_err(|_| err_response(StatusCode::INTERNAL_SERVER_ERROR, "JWT generation failed"))?;
    let devices = fetch_devices(pool, user_id).await.unwrap_or_default();

    Ok((
        StatusCode::CREATED,
        Json(AuthResponse {
            token,
            user: UserPublic {
                id: user_id,
                email,
                display_name,
                created_at,
            },
            device_id,
            devices,
        }),
    ))
}

pub async fn login(
    State(state): State<AppState>,
    Json(req): Json<LoginRequest>,
) -> Result<(StatusCode, Json<AuthResponse>), (StatusCode, Json<Value>)> {
    let pool = ensure_db(&state).await?;
    let email = req.email.trim().to_lowercase();

    let row = sqlx::query(
        "SELECT id, email, display_name, password_hash, created_at FROM users WHERE email = $1",
    )
    .bind(&email)
    .fetch_optional(pool)
    .await
    .map_err(|_| err_response(StatusCode::INTERNAL_SERVER_ERROR, "Database error"))?
    .ok_or_else(|| err_response(StatusCode::UNAUTHORIZED, "Invalid email or password"))?;

    let password_hash: String = row.get("password_hash");
    if !verify_password(&req.password, &password_hash) {
        return Err(err_response(StatusCode::UNAUTHORIZED, "Invalid email or password"));
    }

    let user_id: Uuid = row.get("id");
    let display_name: String = row.get("display_name");
    let created_at: DateTime<Utc> = row.get("created_at");

    let device_id = Uuid::new_v4();
    let platform = req.platform.unwrap_or_else(|| "unknown".to_string());
    let device_name = req.device_name.unwrap_or_else(|| format!("Sona {platform}"));

    let _ = sqlx::query(
        "INSERT INTO devices (id, user_id, platform, device_name, last_seen_at) VALUES ($1, $2, $3, $4, now())",
    )
    .bind(device_id)
    .bind(user_id)
    .bind(&platform)
    .bind(&device_name)
    .execute(pool)
    .await;

    let token = create_jwt(user_id, &email, &state.config.jwt_secret, state.config.jwt_ttl_hours)
        .map_err(|_| err_response(StatusCode::INTERNAL_SERVER_ERROR, "JWT generation failed"))?;
    let devices = fetch_devices(pool, user_id).await.unwrap_or_default();

    Ok((
        StatusCode::OK,
        Json(AuthResponse {
            token,
            user: UserPublic {
                id: user_id,
                email,
                display_name,
                created_at,
            },
            device_id,
            devices,
        }),
    ))
}

pub async fn refresh(
    State(state): State<AppState>,
    headers: HeaderMap,
) -> Result<Json<Value>, (StatusCode, Json<Value>)> {
    let pool = ensure_db(&state).await?;
    let user_id = extract_bearer_user_id(&headers, &state.config.jwt_secret)
        .map_err(|e| err_response(StatusCode::UNAUTHORIZED, &e))?;

    let row = sqlx::query("SELECT email FROM users WHERE id = $1")
        .bind(user_id)
        .fetch_optional(pool)
        .await
        .map_err(|_| err_response(StatusCode::INTERNAL_SERVER_ERROR, "Database error"))?
        .ok_or_else(|| err_response(StatusCode::UNAUTHORIZED, "User not found"))?;

    let email: String = row.get("email");
    let token = create_jwt(user_id, &email, &state.config.jwt_secret, state.config.jwt_ttl_hours)
        .map_err(|_| err_response(StatusCode::INTERNAL_SERVER_ERROR, "JWT generation failed"))?;

    Ok(Json(json!({ "token": token })))
}

pub async fn me(
    State(state): State<AppState>,
    headers: HeaderMap,
) -> Result<Json<MeResponse>, (StatusCode, Json<Value>)> {
    let pool = ensure_db(&state).await?;
    let user_id = extract_bearer_user_id(&headers, &state.config.jwt_secret)
        .map_err(|e| err_response(StatusCode::UNAUTHORIZED, &e))?;

    let row = sqlx::query("SELECT id, email, display_name, created_at FROM users WHERE id = $1")
        .bind(user_id)
        .fetch_optional(pool)
        .await
        .map_err(|_| err_response(StatusCode::INTERNAL_SERVER_ERROR, "Database error"))?
        .ok_or_else(|| err_response(StatusCode::UNAUTHORIZED, "User not found"))?;

    let devices = fetch_devices(pool, user_id).await.unwrap_or_default();
    Ok(Json(MeResponse {
        user: UserPublic {
            id: row.get("id"),
            email: row.get("email"),
            display_name: row.get("display_name"),
            created_at: row.get("created_at"),
        },
        devices,
    }))
}
