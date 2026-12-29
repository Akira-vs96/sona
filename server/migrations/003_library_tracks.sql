-- PostgreSQL migration 003: Full library metadata sync (LWW, tombstones)
CREATE TABLE IF NOT EXISTS library_tracks (
  user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  track_id TEXT NOT NULL,
  source_type TEXT NOT NULL DEFAULT 'online',
  title TEXT NOT NULL DEFAULT '',
  artist TEXT NOT NULL DEFAULT '',
  album TEXT NOT NULL DEFAULT '',
  duration_ms BIGINT NOT NULL DEFAULT 0,
  artwork_url TEXT,
  format TEXT NOT NULL DEFAULT 'OPUS',
  added_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  deleted_at TIMESTAMPTZ,
  PRIMARY KEY (user_id, track_id)
);

CREATE INDEX IF NOT EXISTS idx_library_tracks_user_updated ON library_tracks(user_id, updated_at);
