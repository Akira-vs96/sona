use argon2::{
    password_hash::{rand_core::OsRng, PasswordHash, PasswordHasher, PasswordVerifier, SaltString},
    Argon2,
};
use axum::http::HeaderMap;
use chrono::{Duration, Utc};
use jsonwebtoken::{decode, encode, DecodingKey, EncodingKey, Header, Validation};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Claims {
    pub sub: String,
    pub email: String,
    #[serde(default)]
    pub did: Option<String>,
    pub exp: usize,
    pub iat: usize,
}

pub fn hash_password(password: &str) -> Result<String, String> {
    let salt = SaltString::generate(&mut OsRng);
    Argon2::default()
        .hash_password(password.as_bytes(), &salt)
        .map(|h| h.to_string())
        .map_err(|e| format!("Password hash error: {e}"))
}

pub fn verify_password(password: &str, hash: &str) -> bool {
    let parsed = match PasswordHash::new(hash) {
        Ok(p) => p,
        Err(_) => return false,
    };
    Argon2::default()
        .verify_password(password.as_bytes(), &parsed)
        .is_ok()
}

pub fn create_jwt(
    user_id: Uuid,
    email: &str,
    device_id: Option<Uuid>,
    secret: &str,
    ttl_hours: i64,
) -> Result<String, String> {
    let now = Utc::now();
    let exp = now + Duration::hours(ttl_hours);
    let claims = Claims {
        sub: user_id.to_string(),
        email: email.to_string(),
        did: device_id.map(|id| id.to_string()),
        iat: now.timestamp() as usize,
        exp: exp.timestamp() as usize,
    };
    encode(
        &Header::default(),
        &claims,
        &EncodingKey::from_secret(secret.as_bytes()),
    )
    .map_err(|e| format!("JWT encode error: {e}"))
}

pub fn verify_jwt(token: &str, secret: &str) -> Result<Claims, String> {
    decode::<Claims>(
        token,
        &DecodingKey::from_secret(secret.as_bytes()),
        &Validation::default(),
    )
    .map(|data| data.claims)
    .map_err(|e| format!("Invalid token: {e}"))
}

pub fn extract_bearer_claims(headers: &HeaderMap, secret: &str) -> Result<Claims, String> {
    let header_val = headers
        .get("authorization")
        .and_then(|v| v.to_str().ok())
        .ok_or_else(|| "Missing Authorization header".to_string())?;

    let token = header_val
        .strip_prefix("Bearer ")
        .or_else(|| header_val.strip_prefix("bearer "))
        .ok_or_else(|| "Invalid Authorization scheme".to_string())?;

    verify_jwt(token.trim(), secret)
}

pub fn extract_bearer_user_id(headers: &HeaderMap, secret: &str) -> Result<Uuid, String> {
    let claims = extract_bearer_claims(headers, secret)?;
    Uuid::parse_str(&claims.sub).map_err(|_| "Invalid subject UUID".to_string())
}

pub fn extract_bearer_user_and_device(
    headers: &HeaderMap,
    secret: &str,
) -> Result<(Uuid, Uuid), String> {
    let claims = extract_bearer_claims(headers, secret)?;
    let user_id = Uuid::parse_str(&claims.sub).map_err(|_| "Invalid subject UUID".to_string())?;
    let did = claims
        .did
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .ok_or_else(|| "Missing device claim".to_string())?;
    let device_id = Uuid::parse_str(did).map_err(|_| "Invalid device UUID".to_string())?;
    Ok((user_id, device_id))
}
