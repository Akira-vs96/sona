use axum::{
    extract::State,
    http::{HeaderMap, StatusCode},
    Json,
};
use chrono::{DateTime, TimeZone, Utc};
use serde_json::{json, Value};
use sqlx::Row;

use crate::{
    auth::extract_bearer_user_id,
    models::{
        DeltaSyncRequest, DeltaSyncResponse, SyncFavorite, SyncPlayHistory, SyncPlaybackState,
        SyncPlaylist, SyncPlaylistTrack, SyncSetting,
    },
    routes::auth::fetch_devices,
    AppState,
};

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

    let user_id = extract_bearer_user_id(&headers, &state.config.jwt_secret)
        .map_err(|e| err_response(StatusCode::UNAUTHORIZED, &e))?;

    let since: DateTime<Utc> = req
        .since
        .unwrap_or_else(|| Utc.timestamp_opt(0, 0).single().unwrap());

    let mut tx = pool
        .begin()
        .await
        .map_err(|_| err_response(StatusCode::INTERNAL_SERVER_ERROR, "Transaction failed"))?;

    // Update device heartbeat if provided
    if let (Some(device_id), Some(platform)) = (req.device_id, req.platform.as_deref()) {
        let name = req
            .device_name
            .clone()
            .unwrap_or_else(|| format!("Sona {platform}"));
        let _ = sqlx::query(
            r#"
            INSERT INTO devices (id, user_id, platform, device_name, last_seen_at)
            VALUES ($1, $2, $3, $4, now())
            ON CONFLICT (id) DO UPDATE SET
                platform = EXCLUDED.platform,
                device_name = EXCLUDED.device_name,
                last_seen_at = now()
            "#,
        )
        .bind(device_id)
        .bind(user_id)
        .bind(platform)
        .bind(name)
        .execute(&mut *tx)
        .await;
    }

    // Apply client favorites (last-write-wins by updated_at)
    for fav in &req.favorites {
        let _ = sqlx::query(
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
        .await;
    }

    // Apply playlists
    for pl in &req.playlists {
        let _ = sqlx::query(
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
        .await;
    }

    // Apply playlist tracks
    for pt in &req.playlist_tracks {
        let _ = sqlx::query(
            r#"
            INSERT INTO playlist_tracks (playlist_id, track_id, user_id, position, updated_at, deleted_at)
            VALUES ($1, $2, $3, $4, $5, $6)
            ON CONFLICT (user_id, playlist_id, track_id) DO UPDATE SET
                position = EXCLUDED.position,
                updated_at = EXCLUDED.updated_at,
                deleted_at = EXCLUDED.deleted_at
            WHERE EXCLUDED.updated_at >= playlist_tracks.updated_at
            "#,
        )
        .bind(&pt.playlist_id)
        .bind(&pt.track_id)
        .bind(user_id)
        .bind(pt.position)
        .bind(pt.updated_at)
        .bind(pt.deleted_at)
        .execute(&mut *tx)
        .await;
    }

    // Apply play history
    for h in &req.play_history {
        let _ = sqlx::query(
            r#"
            INSERT INTO play_history (id, user_id, track_id, played_at, position_ms, updated_at, deleted_at)
            VALUES ($1, $2, $3, $4, $5, $6, $7)
            ON CONFLICT (user_id, id) DO UPDATE SET
                played_at = EXCLUDED.played_at,
                position_ms = EXCLUDED.position_ms,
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
        .bind(h.updated_at)
        .bind(h.deleted_at)
        .execute(&mut *tx)
        .await;
    }

    // Apply playback state
    if let Some(ps) = &req.playback_state {
        let _ = sqlx::query(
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
        .await;
    }

    // Apply settings
    for s in &req.settings {
        let _ = sqlx::query(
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
        .await;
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
        "SELECT playlist_id, track_id, position, updated_at, deleted_at FROM playlist_tracks WHERE user_id = $1 AND updated_at > $2",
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
        updated_at: r.get("updated_at"),
        deleted_at: r.get("deleted_at"),
    })
    .collect();

    let play_history = sqlx::query(
        "SELECT id, track_id, played_at, position_ms, updated_at, deleted_at FROM play_history WHERE user_id = $1 AND updated_at > $2 ORDER BY played_at DESC LIMIT 200",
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
        updated_at: r.get("updated_at"),
        deleted_at: r.get("deleted_at"),
    })
    .collect();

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
        playback_state,
        settings,
        devices,
    }))
}
