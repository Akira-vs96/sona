-- Cloudflare D1 migration 0005: Track artwork blob size for exact R2 quota accounting (5.5 GB Free Tier cap)
ALTER TABLE cloud_tracks ADD COLUMN artwork_size_bytes INTEGER NOT NULL DEFAULT 0;
