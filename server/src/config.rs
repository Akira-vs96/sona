use std::env;

#[derive(Clone, Debug)]
pub struct AppConfig {
    pub port: u16,
    pub database_url: Option<String>,
    pub jwt_secret: String,
    pub jwt_ttl_hours: i64,
}

impl AppConfig {
    pub fn resolve_jwt_secret(env_val: Option<String>, is_release: bool) -> Result<String, String> {
        if let Some(secret) = env_val.map(|s| s.trim().to_string()).filter(|s| !s.is_empty()) {
            return Ok(secret);
        }
        if is_release {
            return Err("JWT_SECRET environment variable must be set in release mode".to_string());
        }
        Ok("sona-dev-only-insecure-secret".to_string())
    }

    pub fn from_env() -> Self {
        let port = env::var("PORT")
            .ok()
            .and_then(|v| v.parse::<u16>().ok())
            .unwrap_or(8080);

        let database_url = env::var("DATABASE_URL")
            .ok()
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty());

        let jwt_secret = Self::resolve_jwt_secret(env::var("JWT_SECRET").ok(), !cfg!(debug_assertions))
            .expect("JWT_SECRET must be configured in production");

        let jwt_ttl_hours = env::var("JWT_TTL_HOURS")
            .ok()
            .and_then(|v| v.parse::<i64>().ok())
            .unwrap_or(24 * 30);

        Self {
            port,
            database_url,
            jwt_secret,
            jwt_ttl_hours,
        }
    }
}
