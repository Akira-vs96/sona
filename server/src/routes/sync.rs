use axum::{
    extract::State,
    http::{HeaderMap, StatusCode},
    Json,
};
use chrono::{DateTime, TimeZone, Utc};
use serde_json::{json, Value};
use sqlx::Row;

use uuid::Uuid;

use crate::{
    auth::extract_bearer_claims,
    models::{
        DeltaSyncRequest, DeltaSyncResponse, SyncCursor, SyncFavorite, SyncLibraryTrack,
        SyncPlayHistory, SyncPlaybackState, SyncPlaylist, SyncPlaylistTrack, SyncSetting,
    },
    routes::auth::fetch_devices,
    AppState,
};

const DEVICE_HEARTBEAT_MIN_SECS: i64 = 600;

fn err_response(status: StatusCode, msg: &str) -> (StatusCode, Json<Value>) {
    (status, Json(json!({ "error": msg })))
}

pub async fn delta_sync(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(req): Json<DeltaSyncRequest>,
) -> Result<Json<DeltaSyncResponse>, (StatusCode, Json<Value>)> {
    let pool = state.pool.as_ref().ok_or_else(|| {
        err_response(
            StatusCode::SERVICE_UNAVAILABLE,
            "DATABASE_URL is not configured on this server",
        )
    })?;
    state.ensure_migrated(pool).await.map_err(|e| {
        tracing::error!("Migration error: {e}");
        err_response(StatusCode::INTERNAL_SERVER_ERROR, "Database initialization failed")
    })?;

    let claims = extract_bearer_claims(&headers, &state.config.jwt_secret)
        .map_err(|e| err_response(StatusCode::UNAUTHORIZED, &e))?;
    let user_id = Uuid::parse_str(&claims.sub)
        .map_err(|_| err_response(StatusCode::UNAUTHORIZED, "Invalid subject UUID"))?;
    let device_id_opt = claims
        .did
        .as_deref()
        .and_then(|s| Uuid::parse_str(s.trim()).ok())
        .or(req.device_id);

    let since: DateTime<Utc> = req
        .since
        .unwrap_or_else(|| Utc.timestamp_opt(0, 0).single().unwrap());

    let mut tx = pool
        .begin()
        .await
        .map_err(|_| err_response(StatusCode::INTERNAL_SERVER_ERROR, "Transaction failed"))?;

    // Verify device is not revoked and throttle last_seen_at writes (once per 10 min)
    if let Some(device_id) = device_id_opt {
        let dev_row = sqlx::query("SELECT last_seen_at FROM devices WHERE id = $1 AND user_id = $2")
            .bind(device_id)
            .bind(user_id)
            .fetch_optional(&mut *tx)
            .await
            .map_err(|_| err_response(StatusCode::INTERNAL_SERVER_ERROR, "Database error"))?;
        let Some(row) = dev_row else {
            return Err(err_response(StatusCode::UNAUTHORIZED, "Device revoked"));
        };
        let last_seen: DateTime<Utc> = row.get("last_seen_at");
        if (Utc::now() - last_seen).num_seconds() >= DEVICE_HEARTBEAT_MIN_SECS {
            if let Some(platform) = req.platform.as_deref() {
                let name = req
                    .device_name
                    .clone()
                    .unwrap_or_else(|| format!("Sona {platform}"));
                sqlx::query(
                    "UPDATE devices SET platform = $3, device_name = $4, last_seen_at = now() WHERE id = $1 AND user_id = $2",
                )
                .bind(device_id)
                .bind(user_id)
                .bind(platform)
                .bind(name)
                .execute(&mut *tx)
                .await
                .map_err(|_| err_response(StatusCode::INTERNAL_SERVER_ERROR, "Failed to update device heartbeat"))?;
            }
        }
    }

    // Apply client favorites (last-write-wins by updated_at)
    for fav in &req.favorites {
        sqlx::query(
            r#"
            INSERT INTO favorites (user_id, track_id, title, artist, album, duration_ms, format, artwork_url, updated_at, deleted_at)
            VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10)
            ON CONFLICT (user_id, track_id) DO UPDATE SET
                title = EXCLUDED.title,
                artist = EXCLUDED.artist,
                album = EXCLUDED.album,
                duration_ms = EXCLUDED.duration_ms,
                format = EXCLUDED.format,
                artwork_url = EXCLUDED.artwork_url,
                updated_at = EXCLUDED.updated_at,
                deleted_at = EXCLUDED.deleted_at
            WHERE EXCLUDED.updated_at >= favorites.updated_at
            "#,
        )
        .bind(user_id)
        .bind(&fav.track_id)
        .bind(&fav.title)
        .bind(&fav.artist)
        .bind(&fav.album)
        .bind(fav.duration_ms)
        .bind(&fav.format)
        .bind(&fav.artwork_url)
        .bind(fav.updated_at)
        .bind(fav.deleted_at)
        .execute(&mut *tx)
        .await
        .map_err(|_| err_response(StatusCode::INTERNAL_SERVER_ERROR, "Failed to sync favorites"))?;
    }

    // Apply playlists
    for pl in &req.playlists {
        sqlx::query(
            r#"
            INSERT INTO playlists (id, user_id, name, updated_at, deleted_at)
            VALUES ($1, $2, $3, $4, $5)
            ON CONFLICT (user_id, id) DO UPDATE SET
                name = EXCLUDED.name,
                updated_at = EXCLUDED.updated_at,
                deleted_at = EXCLUDED.deleted_at
            WHERE EXCLUDED.updated_at >= playlists.updated_at
            "#,
        )
        .bind(&pl.id)
        .bind(user_id)
        .bind(&pl.name)
        .bind(pl.updated_at)
        .bind(pl.deleted_at)
        .execute(&mut *tx)
        .await
        .map_err(|_| err_response(StatusCode::INTERNAL_SERVER_ERROR, "Failed to sync playlists"))?;
    }

    // Apply playlist tracks (with track metadata)
    for pt in &req.playlist_tracks {
        sqlx::query(
            r#"
            INSERT INTO playlist_tracks (
                playlist_id, track_id, user_id, position,
                title, artist, album, duration_ms, artwork_url, source_type, format,
                updated_at, deleted_at
            )
            VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13)
            ON CONFLICT (user_id, playlist_id, track_id) DO UPDATE SET
                position = EXCLUDED.position,
                title = CASE WHEN EXCLUDED.title != '' THEN EXCLUDED.title ELSE playlist_tracks.title END,
                artist = CASE WHEN EXCLUDED.artist != '' THEN EXCLUDED.artist ELSE playlist_tracks.artist END,
                album = CASE WHEN EXCLUDED.album != '' THEN EXCLUDED.album ELSE playlist_tracks.album END,
                duration_ms = CASE WHEN EXCLUDED.duration_ms > 0 THEN EXCLUDED.duration_ms ELSE playlist_tracks.duration_ms END,
                artwork_url = COALESCE(EXCLUDED.artwork_url, playlist_tracks.artwork_url),
                source_type = CASE WHEN EXCLUDED.source_type != '' THEN EXCLUDED.source_type ELSE playlist_tracks.source_type END,
                format = CASE WHEN EXCLUDED.format != '' THEN EXCLUDED.format ELSE playlist_tracks.format END,
                updated_at = EXCLUDED.updated_at,
                deleted_at = EXCLUDED.deleted_at
            WHERE EXCLUDED.updated_at >= playlist_tracks.updated_at
            "#,
        )
        .bind(&pt.playlist_id)
        .bind(&pt.track_id)
        .bind(user_id)
        .bind(pt.position)
        .bind(&pt.title)
        .bind(&pt.artist)
        .bind(&pt.album)
        .bind(pt.duration_ms)
        .bind(&pt.artwork_url)
        .bind(&pt.source_type)
        .bind(&pt.format)
        .bind(pt.updated_at)
        .bind(pt.deleted_at)
        .execute(&mut *tx)
        .await
        .map_err(|_| err_response(StatusCode::INTERNAL_SERVER_ERROR, "Failed to sync playlist tracks"))?;
    }

    // Apply play history (with track metadata)
    for h in &req.play_history {
        sqlx::query(
            r#"
            INSERT INTO play_history (
                id, user_id, track_id, played_at, position_ms,
                title, artist, album, duration_ms, artwork_url, source_type, format,
                updated_at, deleted_at
            )
            VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, $14)
            ON CONFLICT (user_id, id) DO UPDATE SET
                played_at = EXCLUDED.played_at,
                position_ms = EXCLUDED.position_ms,
                title = CASE WHEN EXCLUDED.title != '' THEN EXCLUDED.title ELSE play_history.title END,
                artist = CASE WHEN EXCLUDED.artist != '' THEN EXCLUDED.artist ELSE play_history.artist END,
                album = CASE WHEN EXCLUDED.album != '' THEN EXCLUDED.album ELSE play_history.album END,
                duration_ms = CASE WHEN EXCLUDED.duration_ms > 0 THEN EXCLUDED.duration_ms ELSE play_history.duration_ms END,
                artwork_url = COALESCE(EXCLUDED.artwork_url, play_history.artwork_url),
                source_type = CASE WHEN EXCLUDED.source_type != '' THEN EXCLUDED.source_type ELSE play_history.source_type END,
                format = CASE WHEN EXCLUDED.format != '' THEN EXCLUDED.format ELSE play_history.format END,
                updated_at = EXCLUDED.updated_at,
                deleted_at = EXCLUDED.deleted_at
            WHERE EXCLUDED.updated_at >= play_history.updated_at
            "#,
        )
        .bind(&h.id)
        .bind(user_id)
        .bind(&h.track_id)
        .bind(h.played_at)
        .bind(h.position_ms)
        .bind(&h.title)
        .bind(&h.artist)
        .bind(&h.album)
        .bind(h.duration_ms)
        .bind(&h.artwork_url)
        .bind(&h.source_type)
        .bind(&h.format)
        .bind(h.updated_at)
        .bind(h.deleted_at)
        .execute(&mut *tx)
        .await
        .map_err(|_| err_response(StatusCode::INTERNAL_SERVER_ERROR, "Failed to sync play history"))?;
    }

    // Apply library tracks (metadata-only, LWW by updated_at)
    for lt in &req.library_tracks {
        if lt.track_id.is_empty()
            || lt.track_id.starts_with("bench_")
            || lt.artist == "Sona Audio Lab"
            || lt.album == "Benchmark Suite"
            || lt.title.starts_with("Bench Track ")
        {
            continue;
        }
        sqlx::query(
            r#"
            INSERT INTO library_tracks (
                user_id, track_id, source_type, title, artist, album,
                duration_ms, artwork_url, format, added_at, updated_at, deleted_at
            )
            VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12)
            ON CONFLICT (user_id, track_id) DO UPDATE SET
                source_type = CASE WHEN EXCLUDED.source_type != '' THEN EXCLUDED.source_type ELSE library_tracks.source_type END,
                title = CASE WHEN EXCLUDED.title != '' AND EXCLUDED.title != 'Track' THEN EXCLUDED.title ELSE library_tracks.title END,
                artist = CASE WHEN EXCLUDED.artist != '' AND EXCLUDED.artist != 'Unknown Artist' THEN EXCLUDED.artist ELSE library_tracks.artist END,
                album = CASE WHEN EXCLUDED.album != '' AND EXCLUDED.album != 'Album' THEN EXCLUDED.album ELSE library_tracks.album END,
                duration_ms = CASE WHEN EXCLUDED.duration_ms > 0 THEN EXCLUDED.duration_ms ELSE library_tracks.duration_ms END,
                artwork_url = COALESCE(EXCLUDED.artwork_url, library_tracks.artwork_url),
                format = CASE WHEN EXCLUDED.format != '' THEN EXCLUDED.format ELSE library_tracks.format END,
                updated_at = EXCLUDED.updated_at,
                deleted_at = EXCLUDED.deleted_at
            WHERE EXCLUDED.updated_at >= library_tracks.updated_at
            "#,
        )
        .bind(user_id)
        .bind(&lt.track_id)
        .bind(&lt.source_type)
        .bind(&lt.title)
        .bind(&lt.artist)
        .bind(&lt.album)
        .bind(lt.duration_ms)
        .bind(&lt.artwork_url)
        .bind(&lt.format)
        .bind(lt.added_at)
        .bind(lt.updated_at)
        .bind(lt.deleted_at)
        .execute(&mut *tx)
        .await
        .map_err(|_| err_response(StatusCode::INTERNAL_SERVER_ERROR, "Failed to sync library tracks"))?;
    }

    // Apply playback state
    if let Some(ps) = &req.playback_state {
        sqlx::query(
            r#"
            INSERT INTO playback_state (user_id, track_id, position_ms, queue_json, updated_at)
            VALUES ($1, $2, $3, $4, $5)
            ON CONFLICT (user_id) DO UPDATE SET
                track_id = EXCLUDED.track_id,
                position_ms = EXCLUDED.position_ms,
                queue_json = EXCLUDED.queue_json,
                updated_at = EXCLUDED.updated_at
            WHERE EXCLUDED.updated_at >= playback_state.updated_at
            "#,
        )
        .bind(user_id)
        .bind(&ps.track_id)
        .bind(ps.position_ms)
        .bind(&ps.queue_json)
        .bind(ps.updated_at)
        .execute(&mut *tx)
        .await
        .map_err(|_| err_response(StatusCode::INTERNAL_SERVER_ERROR, "Failed to sync playback state"))?;
    }

    // Apply settings
    for s in &req.settings {
        sqlx::query(
            r#"
            INSERT INTO user_settings (user_id, key, value, updated_at)
            VALUES ($1, $2, $3, $4)
            ON CONFLICT (user_id, key) DO UPDATE SET
                value = EXCLUDED.value,
                updated_at = EXCLUDED.updated_at
            WHERE EXCLUDED.updated_at >= user_settings.updated_at
            "#,
        )
        .bind(user_id)
        .bind(&s.key)
        .bind(&s.value)
        .bind(s.updated_at)
        .execute(&mut *tx)
        .await
        .map_err(|_| err_response(StatusCode::INTERNAL_SERVER_ERROR, "Failed to sync settings"))?;
    }

    tx.commit()
        .await
        .map_err(|_| err_response(StatusCode::INTERNAL_SERVER_ERROR, "Commit failed"))?;

    // Pull deltas since requested timestamp
    let favorites = sqlx::query(
        "SELECT track_id, title, artist, album, duration_ms, format, artwork_url, updated_at, deleted_at FROM favorites WHERE user_id = $1 AND updated_at > $2",
    )
    .bind(user_id)
    .bind(since)
    .fetch_all(pool)
    .await
    .unwrap_or_default()
    .into_iter()
    .map(|r| SyncFavorite {
        track_id: r.get("track_id"),
        title: r.get("title"),
        artist: r.get("artist"),
        album: r.get("album"),
        duration_ms: r.get("duration_ms"),
        format: r.get("format"),
        artwork_url: r.get("artwork_url"),
        updated_at: r.get("updated_at"),
        deleted_at: r.get("deleted_at"),
    })
    .collect();

    let playlists = sqlx::query(
        "SELECT id, name, updated_at, deleted_at FROM playlists WHERE user_id = $1 AND updated_at > $2",
    )
    .bind(user_id)
    .bind(since)
    .fetch_all(pool)
    .await
    .unwrap_or_default()
    .into_iter()
    .map(|r| SyncPlaylist {
        id: r.get("id"),
        name: r.get("name"),
        updated_at: r.get("updated_at"),
        deleted_at: r.get("deleted_at"),
    })
    .collect();

    let playlist_tracks = sqlx::query(
        "SELECT playlist_id, track_id, position, title, artist, album, duration_ms, artwork_url, source_type, format, updated_at, deleted_at FROM playlist_tracks WHERE user_id = $1 AND updated_at > $2",
    )
    .bind(user_id)
    .bind(since)
    .fetch_all(pool)
    .await
    .unwrap_or_default()
    .into_iter()
    .map(|r| SyncPlaylistTrack {
        playlist_id: r.get("playlist_id"),
        track_id: r.get("track_id"),
        position: r.get("position"),
        title: r.get("title"),
        artist: r.get("artist"),
        album: r.get("album"),
        duration_ms: r.get("duration_ms"),
        artwork_url: r.get("artwork_url"),
        source_type: r.get("source_type"),
        format: r.get("format"),
        updated_at: r.get("updated_at"),
        deleted_at: r.get("deleted_at"),
    })
    .collect();

    let play_history = sqlx::query(
        "SELECT id, track_id, played_at, position_ms, title, artist, album, duration_ms, artwork_url, source_type, format, updated_at, deleted_at FROM play_history WHERE user_id = $1 AND updated_at > $2 ORDER BY played_at DESC LIMIT 200",
    )
    .bind(user_id)
    .bind(since)
    .fetch_all(pool)
    .await
    .unwrap_or_default()
    .into_iter()
    .map(|r| SyncPlayHistory {
        id: r.get("id"),
        track_id: r.get("track_id"),
        played_at: r.get("played_at"),
        position_ms: r.get("position_ms"),
        title: r.get("title"),
        artist: r.get("artist"),
        album: r.get("album"),
        duration_ms: r.get("duration_ms"),
        artwork_url: r.get("artwork_url"),
        source_type: r.get("source_type"),
        format: r.get("format"),
        updated_at: r.get("updated_at"),
        deleted_at: r.get("deleted_at"),
    })
    .collect();

    let mut library_tracks: Vec<SyncLibraryTrack> = if let Some(ref cur) = req.library_tracks_cursor {
        sqlx::query(
            "SELECT track_id, source_type, title, artist, album, duration_ms, artwork_url, format, added_at, updated_at, deleted_at FROM library_tracks WHERE user_id = $1 AND (updated_at > $2 OR (updated_at = $2 AND track_id > $3)) ORDER BY updated_at ASC, track_id ASC LIMIT 501",
        )
        .bind(user_id)
        .bind(cur.updated_at)
        .bind(&cur.track_id)
        .fetch_all(pool)
        .await
        .unwrap_or_default()
    } else {
        sqlx::query(
            "SELECT track_id, source_type, title, artist, album, duration_ms, artwork_url, format, added_at, updated_at, deleted_at FROM library_tracks WHERE user_id = $1 AND updated_at > $2 ORDER BY updated_at ASC, track_id ASC LIMIT 501",
        )
        .bind(user_id)
        .bind(since)
        .fetch_all(pool)
        .await
        .unwrap_or_default()
    }
    .into_iter()
    .map(|r| SyncLibraryTrack {
        track_id: r.get("track_id"),
        source_type: r.get("source_type"),
        title: r.get("title"),
        artist: r.get("artist"),
        album: r.get("album"),
        duration_ms: r.get("duration_ms"),
        artwork_url: r.get("artwork_url"),
        format: r.get("format"),
        added_at: r.get("added_at"),
        updated_at: r.get("updated_at"),
        deleted_at: r.get("deleted_at"),
    })
    .collect();
    let has_more = library_tracks.len() > 500;
    if has_more {
        library_tracks.truncate(500);
    }
    let next_cursor = if has_more {
        library_tracks.last().map(|t| SyncCursor {
            updated_at: t.updated_at,
            track_id: t.track_id.clone(),
        })
    } else {
        None
    };

    let playback_state = sqlx::query(
        "SELECT track_id, position_ms, queue_json, updated_at FROM playback_state WHERE user_id = $1 AND updated_at > $2",
    )
    .bind(user_id)
    .bind(since)
    .fetch_optional(pool)
    .await
    .ok()
    .flatten()
    .map(|r| SyncPlaybackState {
        track_id: r.get("track_id"),
        position_ms: r.get("position_ms"),
        queue_json: r.get("queue_json"),
        updated_at: r.get("updated_at"),
    });

    let settings = sqlx::query(
        "SELECT key, value, updated_at FROM user_settings WHERE user_id = $1 AND updated_at > $2",
    )
    .bind(user_id)
    .bind(since)
    .fetch_all(pool)
    .await
    .unwrap_or_default()
    .into_iter()
    .map(|r| SyncSetting {
        key: r.get("key"),
        value: r.get("value"),
        updated_at: r.get("updated_at"),
    })
    .collect();

    let devices = fetch_devices(pool, user_id).await.unwrap_or_default();

    Ok(Json(DeltaSyncResponse {
        server_time: Utc::now(),
        favorites,
        playlists,
        playlist_tracks,
        play_history,
        library_tracks,
        has_more,
        next_cursor,
        playback_state,
        settings,
        devices,
    }))
}
