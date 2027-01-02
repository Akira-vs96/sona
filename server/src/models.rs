use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct UserPublic {
    pub id: Uuid,
    pub email: String,
    pub display_name: String,
    pub created_at: DateTime<Utc>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DevicePublic {
    pub id: Uuid,
    pub platform: String,
    pub device_name: String,
    pub last_seen_at: DateTime<Utc>,
}

#[derive(Debug, Clone, Deserialize)]
pub struct RegisterRequest {
    pub email: String,
    pub display_name: String,
    pub password: String,
    pub device_id: Option<Uuid>,
    pub platform: Option<String>,
    pub device_name: Option<String>,
}

#[derive(Debug, Clone, Deserialize)]
pub struct LoginRequest {
    pub email: String,
    pub password: String,
    pub device_id: Option<Uuid>,
    pub platform: Option<String>,
    pub device_name: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
pub struct AuthResponse {
    pub token: String,
    pub user: UserPublic,
    pub device_id: Uuid,
    pub devices: Vec<DevicePublic>,
}

#[derive(Debug, Clone, Serialize)]
pub struct MeResponse {
    pub user: UserPublic,
    pub devices: Vec<DevicePublic>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SyncFavorite {
    pub track_id: String,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub duration_ms: i64,
    pub format: String,
    pub artwork_url: Option<String>,
    pub updated_at: DateTime<Utc>,
    pub deleted_at: Option<DateTime<Utc>>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SyncPlaylist {
    pub id: String,
    pub name: String,
    pub updated_at: DateTime<Utc>,
    pub deleted_at: Option<DateTime<Utc>>,
}

fn default_source_type() -> String {
    "online".to_string()
}

fn default_format() -> String {
    "OPUS".to_string()
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SyncPlaylistTrack {
    pub playlist_id: String,
    pub track_id: String,
    pub position: i32,
    #[serde(default)]
    pub title: String,
    #[serde(default)]
    pub artist: String,
    #[serde(default)]
    pub album: String,
    #[serde(default)]
    pub duration_ms: i64,
    #[serde(default)]
    pub artwork_url: Option<String>,
    #[serde(default = "default_source_type")]
    pub source_type: String,
    #[serde(default = "default_format")]
    pub format: String,
    pub updated_at: DateTime<Utc>,
    pub deleted_at: Option<DateTime<Utc>>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SyncPlayHistory {
    pub id: String,
    pub track_id: String,
    pub played_at: DateTime<Utc>,
    pub position_ms: i64,
    #[serde(default)]
    pub title: String,
    #[serde(default)]
    pub artist: String,
    #[serde(default)]
    pub album: String,
    #[serde(default)]
    pub duration_ms: i64,
    #[serde(default)]
    pub artwork_url: Option<String>,
    #[serde(default = "default_source_type")]
    pub source_type: String,
    #[serde(default = "default_format")]
    pub format: String,
    pub updated_at: DateTime<Utc>,
    pub deleted_at: Option<DateTime<Utc>>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SyncPlaybackState {
    pub track_id: Option<String>,
    pub position_ms: i64,
    pub queue_json: String,
    pub updated_at: DateTime<Utc>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SyncSetting {
    pub key: String,
    pub value: String,
    pub updated_at: DateTime<Utc>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SyncLibraryTrack {
    pub track_id: String,
    #[serde(default = "default_source_type")]
    pub source_type: String,
    #[serde(default)]
    pub title: String,
    #[serde(default)]
    pub artist: String,
    #[serde(default)]
    pub album: String,
    #[serde(default)]
    pub duration_ms: i64,
    #[serde(default)]
    pub artwork_url: Option<String>,
    #[serde(default = "default_format")]
    pub format: String,
    pub added_at: DateTime<Utc>,
    pub updated_at: DateTime<Utc>,
    pub deleted_at: Option<DateTime<Utc>>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SyncCursor {
    pub updated_at: DateTime<Utc>,
    pub track_id: String,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct DeltaSyncRequest {
    pub since: Option<DateTime<Utc>>,
    pub library_tracks_cursor: Option<SyncCursor>,
    pub device_id: Option<Uuid>,
    pub platform: Option<String>,
    pub device_name: Option<String>,
    #[serde(default)]
    pub favorites: Vec<SyncFavorite>,
    #[serde(default)]
    pub playlists: Vec<SyncPlaylist>,
    #[serde(default)]
    pub playlist_tracks: Vec<SyncPlaylistTrack>,
    #[serde(default)]
    pub play_history: Vec<SyncPlayHistory>,
    #[serde(default)]
    pub library_tracks: Vec<SyncLibraryTrack>,
    pub playback_state: Option<SyncPlaybackState>,
    #[serde(default)]
    pub settings: Vec<SyncSetting>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DeltaSyncResponse {
    pub server_time: DateTime<Utc>,
    pub favorites: Vec<SyncFavorite>,
    pub playlists: Vec<SyncPlaylist>,
    pub playlist_tracks: Vec<SyncPlaylistTrack>,
    pub play_history: Vec<SyncPlayHistory>,
    pub library_tracks: Vec<SyncLibraryTrack>,
    #[serde(default)]
    pub has_more: bool,
    #[serde(default)]
    pub next_cursor: Option<SyncCursor>,
    pub playback_state: Option<SyncPlaybackState>,
    pub settings: Vec<SyncSetting>,
    pub devices: Vec<DevicePublic>,
}

/// Pure last-write-wins merge helper for testing and verification.
pub fn should_apply_lww(incoming: DateTime<Utc>, existing: Option<DateTime<Utc>>) -> bool {
    match existing {
        None => true,
        Some(ex) => incoming >= ex,
    }
}
