-- Cloudflare D1 migration 0006: Full library metadata sync (LWW, tombstones, Free Tier)
CREATE TABLE IF NOT EXISTS library_tracks (
  user_id TEXT NOT NULL,
  track_id TEXT NOT NULL,
  source_type TEXT NOT NULL DEFAULT 'online',
  title TEXT NOT NULL DEFAULT '',
  artist TEXT NOT NULL DEFAULT '',
  album TEXT NOT NULL DEFAULT '',
  duration_ms INTEGER NOT NULL DEFAULT 0,
  artwork_url TEXT,
  format TEXT NOT NULL DEFAULT 'OPUS',
  added_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  deleted_at TEXT,
  PRIMARY KEY (user_id, track_id)
);

CREATE INDEX IF NOT EXISTS idx_library_tracks_user_updated ON library_tracks(user_id, updated_at);
