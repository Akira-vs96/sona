-- Cloudflare D1 migration 0004: Cloud-synced local audio tracks metadata (R2 Free Tier)
CREATE TABLE IF NOT EXISTS cloud_tracks (
  user_id TEXT NOT NULL,
  track_id TEXT NOT NULL,
  sha256 TEXT NOT NULL,
  r2_key TEXT NOT NULL,
  artwork_r2_key TEXT,
  artwork_size_bytes INTEGER NOT NULL DEFAULT 0,
  file_size_bytes INTEGER NOT NULL DEFAULT 0,
  mime_type TEXT NOT NULL DEFAULT 'application/octet-stream',
  title TEXT NOT NULL DEFAULT '',
  artist TEXT NOT NULL DEFAULT '',
  album TEXT NOT NULL DEFAULT '',
  duration_ms INTEGER NOT NULL DEFAULT 0,
  format TEXT NOT NULL DEFAULT 'AUDIO',
  sample_rate INTEGER,
  bit_depth INTEGER,
  bitrate_kbps INTEGER,
  updated_at TEXT NOT NULL,
  deleted_at TEXT,
  PRIMARY KEY (user_id, track_id)
);

CREATE INDEX IF NOT EXISTS idx_cloud_tracks_user_updated ON cloud_tracks(user_id, updated_at);
CREATE INDEX IF NOT EXISTS idx_cloud_tracks_user_sha ON cloud_tracks(user_id, sha256);
CREATE INDEX IF NOT EXISTS idx_cloud_tracks_r2_key ON cloud_tracks(r2_key);
