/**
 * Sona Delta-Sync API — Cloudflare Workers + D1 (100% Free Tier, zero cold starts)
 * Zero external dependencies: uses pure Web Crypto (PBKDF2-SHA256 + HMAC-SHA256 JWT).
 */

const CORS_HEADERS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, POST, PUT, DELETE, OPTIONS",
  "Access-Control-Allow-Headers": "Content-Type, Authorization, X-Device-Id, X-Sona-Sha256, X-Sona-Meta, Range",
  "Access-Control-Expose-Headers": "Content-Range, Accept-Ranges, Content-Length, ETag",
};

const CLOUD_QUOTA_LIMIT_BYTES = 5_500_000_000; // 5.5 GB decimal (shared account ceiling: 5.5 + 2.5 + 0.5 = 8.5 GB < 10 GB R2 Free Tier)
const CLOUD_MAX_FILE_BYTES = 104857600; // 100 MiB per track
const CLOUD_MAX_ARTWORK_BYTES = 524288; // 512 KiB per artwork

const AUTH_RATE_LIMIT_MAX = 20;
const AUTH_RATE_LIMIT_WINDOW_MS = 5 * 60 * 1000;
const CLOUD_UPLOAD_RATE_LIMIT_MAX = 30;
const CLOUD_DELETE_RATE_LIMIT_MAX = 60;
const CLOUD_STREAM_RATE_LIMIT_MAX = 200;
const SYNC_RATE_LIMIT_MAX = 60;
const MAX_DELTA_FAVORITES = 500;
const MAX_DELTA_PLAYLISTS = 200;
const MAX_DELTA_PLAYLIST_TRACKS = 500;
const MAX_DELTA_HISTORY = 500;
const MAX_DELTA_LIBRARY_TRACKS = 200;
const MAX_DELTA_SETTINGS = 200;
const MAX_DELTA_TOTAL_STMTS = 1200;
const MAX_RATE_KEYS = 5_000;
const memRateLimits = new Map();
let lastAuthRlPruneMs = 0;

function safeDecodeParam(raw) {
  try {
    return decodeURIComponent(raw);
  } catch {
    return null;
  }
}

function getClientIp(request) {
  return (
    request.headers.get("cf-connecting-ip") ||
    request.headers.get("x-forwarded-for")?.split(",")[0]?.trim() ||
    "unknown"
  );
}

function checkMemRateLimit(key, max, windowMs = AUTH_RATE_LIMIT_WINDOW_MS) {
  const now = Date.now();
  if (memRateLimits.size >= MAX_RATE_KEYS && !memRateLimits.has(key)) {
    for (const [k, entry] of memRateLimits) {
      if (now - entry.windowStart >= windowMs) memRateLimits.delete(k);
    }
    if (memRateLimits.size >= MAX_RATE_KEYS) {
      const oldest = memRateLimits.keys().next().value;
      if (oldest !== undefined) memRateLimits.delete(oldest);
    }
  }
  const local = memRateLimits.get(key);
  if (local && now - local.windowStart < windowMs) {
    if (local.count >= max) {
      const retrySec = Math.max(1, Math.ceil((windowMs - (now - local.windowStart)) / 1000));
      return { allowed: false, retryAfter: retrySec };
    }
    local.count += 1;
  } else {
    memRateLimits.set(key, { count: 1, windowStart: now });
  }
  return { allowed: true, retryAfter: 0 };
}

class ConfigError extends Error {
  constructor(message) {
    super(message);
    this.name = "ConfigError";
  }
}

function requireJwtSecret(env) {
  const secret = String(env?.JWT_SECRET || "").trim();
  if (!secret) {
    throw new ConfigError("Server misconfigured: JWT_SECRET is not set");
  }
  return secret;
}

async function checkAuthRateLimit(request, env, { persistToD1 = true } = {}) {
  const ip = getClientIp(request);
  const key = `auth:${ip}`;
  const now = Date.now();

  // Fast in-isolate window check
  const localRes = checkMemRateLimit(key, AUTH_RATE_LIMIT_MAX, AUTH_RATE_LIMIT_WINDOW_MS);
  if (!localRes.allowed) {
    return localRes;
  }

  // Skip D1 writes on read-only endpoints (e.g. GET /api/v1/auth/me)
  if (!persistToD1) {
    return { allowed: true, retryAfter: 0 };
  }

  // Persistent D1 counter (best-effort if table exists)
  if (env?.DB) {
    try {
      if (now - lastAuthRlPruneMs >= AUTH_RATE_LIMIT_WINDOW_MS) {
        lastAuthRlPruneMs = now;
        const staleBefore = now - AUTH_RATE_LIMIT_WINDOW_MS * 2;
        await env.DB.prepare("DELETE FROM auth_rate_limits WHERE window_start < ?")
          .bind(staleBefore)
          .run()
          .catch(() => {});
      }
      const row = await env.DB.prepare("SELECT count, window_start FROM auth_rate_limits WHERE key = ?")
        .bind(key)
        .first();
      if (row && now - Number(row.window_start) < AUTH_RATE_LIMIT_WINDOW_MS) {
        const nextCount = Number(row.count) + 1;
        await env.DB.prepare("UPDATE auth_rate_limits SET count = ? WHERE key = ?")
          .bind(nextCount, key)
          .run();
        if (nextCount > AUTH_RATE_LIMIT_MAX) {
          const retrySec = Math.ceil((AUTH_RATE_LIMIT_WINDOW_MS - (now - Number(row.window_start))) / 1000);
          return { allowed: false, retryAfter: retrySec };
        }
      } else {
        await env.DB.prepare(
          "INSERT INTO auth_rate_limits (key, count, window_start) VALUES (?, 1, ?) ON CONFLICT(key) DO UPDATE SET count = 1, window_start = excluded.window_start",
        )
          .bind(key, now)
          .run();
      }
    } catch {
      // Ignore if migration 0002 hasn't been applied yet; memory limiter still enforces limit
    }
  }
  return { allowed: true, retryAfter: 0 };
}

function jsonResponse(data, status = 200, extraHeaders = {}) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { "Content-Type": "application/json", ...CORS_HEADERS, ...extraHeaders },
  });
}

function errResponse(msg, status = 400) {
  return jsonResponse({ error: msg }, status);
}

function toBase64Url(bytes) {
  let binary = "";
  for (let i = 0; i < bytes.length; i++) binary += String.fromCharCode(bytes[i]);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}

function fromBase64Url(str) {
  const pad = "=".repeat((4 - (str.length % 4)) % 4);
  const b64 = (str + pad).replace(/-/g, "+").replace(/_/g, "/");
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

async function hashPassword(password) {
  const enc = new TextEncoder();
  const salt = crypto.getRandomValues(new Uint8Array(16));
  const key = await crypto.subtle.importKey("raw", enc.encode(password), "PBKDF2", false, ["deriveBits"]);
  const bits = await crypto.subtle.deriveBits(
    { name: "PBKDF2", salt, iterations: 100000, hash: "SHA-256" },
    key,
    256,
  );
  return `pbkdf2$${toBase64Url(salt)}$${toBase64Url(new Uint8Array(bits))}`;
}

async function verifyPassword(password, stored) {
  const parts = String(stored || "").split("$");
  if (parts.length !== 3 || parts[0] !== "pbkdf2") return false;
  const enc = new TextEncoder();
  const salt = fromBase64Url(parts[1]);
  const expected = parts[2];
  const key = await crypto.subtle.importKey("raw", enc.encode(password), "PBKDF2", false, ["deriveBits"]);
  const bits = await crypto.subtle.deriveBits(
    { name: "PBKDF2", salt, iterations: 100000, hash: "SHA-256" },
    key,
    256,
  );
  const actual = toBase64Url(new Uint8Array(bits));
  if (actual.length !== expected.length) return false;
  let diff = 0;
  for (let i = 0; i < actual.length; i++) diff |= actual.charCodeAt(i) ^ expected.charCodeAt(i);
  return diff === 0;
}

async function signJwt(payload, secret, ttlSec = 60 * 60 * 24 * 30) {
  const enc = new TextEncoder();
  const header = toBase64Url(enc.encode(JSON.stringify({ alg: "HS256", typ: "JWT" })));
  const now = Math.floor(Date.now() / 1000);
  const full = { ...payload, iat: now, exp: now + ttlSec };
  const body = toBase64Url(enc.encode(JSON.stringify(full)));
  const data = `${header}.${body}`;
  const key = await crypto.subtle.importKey("raw", enc.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const sig = await crypto.subtle.sign("HMAC", key, enc.encode(data));
  return `${data}.${toBase64Url(new Uint8Array(sig))}`;
}

async function verifyJwt(token, secret) {
  try {
    const parts = token.split(".");
    if (parts.length !== 3) return null;
    const enc = new TextEncoder();
    const key = await crypto.subtle.importKey("raw", enc.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["verify"]);
    const ok = await crypto.subtle.verify("HMAC", key, fromBase64Url(parts[2]), enc.encode(`${parts[0]}.${parts[1]}`));
    if (!ok) return null;
    const claims = JSON.parse(new TextDecoder().decode(fromBase64Url(parts[1])));
    if (!claims.exp || claims.exp < Math.floor(Date.now() / 1000)) return null;
    return claims;
  } catch {
    return null;
  }
}

async function getAuthClaims(request, env) {
  const secret = requireJwtSecret(env);
  const header = request.headers.get("authorization") || "";
  const token = header.replace(/^Bearer\s+/i, "").trim();
  if (!token) return null;
  const claims = await verifyJwt(token, secret);
  if (!claims?.sub) return null;
  return { userId: claims.sub, deviceId: claims.did || null, claims };
}

async function getAuthUserId(request, env) {
  const auth = await getAuthClaims(request, env);
  return auth?.userId || null;
}

async function getActiveDevice(db, userId, deviceId) {
  if (!deviceId) return null;
  return await db
    .prepare("SELECT last_seen_at FROM devices WHERE id = ? AND user_id = ?")
    .bind(deviceId, userId)
    .first();
}

const DEVICE_HEARTBEAT_MIN_MS = 10 * 60 * 1000;

async function upsertDevice(db, userId, requestedId, platform, deviceName, now) {
  let deviceId = String(requestedId || "").trim() || crypto.randomUUID();
  const existing = await db.prepare("SELECT user_id FROM devices WHERE id = ?").bind(deviceId).first();
  if (existing && existing.user_id !== userId) {
    deviceId = crypto.randomUUID();
  }
  await db
    .prepare(
      `INSERT INTO devices (id, user_id, platform, device_name, last_seen_at)
       VALUES (?, ?, ?, ?, ?)
       ON CONFLICT(id) DO UPDATE SET
         platform = excluded.platform,
         device_name = excluded.device_name,
         last_seen_at = excluded.last_seen_at
       WHERE devices.user_id = excluded.user_id`,
    )
    .bind(deviceId, userId, platform, deviceName, now)
    .run();
  return deviceId;
}

async function fetchDevices(db, userId) {
  const res = await db
    .prepare("SELECT id, platform, device_name, last_seen_at FROM devices WHERE user_id = ? ORDER BY last_seen_at DESC")
    .bind(userId)
    .all();
  return res.results || [];
}

async function handleRegister(request, env) {
  const secret = requireJwtSecret(env);
  const body = await request.json().catch(() => ({}));
  const email = String(body.email || "").trim().toLowerCase();
  const password = String(body.password || "");
  if (!email.includes("@") || password.length < 6) {
    return errResponse("Valid email and password (6+ chars) are required", 400);
  }
  const displayName = String(body.display_name || "").trim() || email.split("@")[0];
  const userId = crypto.randomUUID();
  const now = new Date().toISOString();
  const pwHash = await hashPassword(password);

  try {
    await env.DB.prepare(
      "INSERT INTO users (id, email, display_name, password_hash, created_at) VALUES (?, ?, ?, ?, ?)",
    )
      .bind(userId, email, displayName, pwHash, now)
      .run();
  } catch (e) {
    if (String(e).includes("UNIQUE")) return errResponse("Email already registered", 409);
    return errResponse("Database error", 500);
  }

  const platform = String(body.platform || "unknown");
  const deviceName = String(body.device_name || `Sona ${platform}`);
  const deviceId = await upsertDevice(env.DB, userId, body.device_id, platform, deviceName, now);

  const token = await signJwt({ sub: userId, email, did: deviceId }, secret);
  const devices = await fetchDevices(env.DB, userId);

  return jsonResponse(
    {
      token,
      user: { id: userId, email, display_name: displayName, created_at: now },
      device_id: deviceId,
      devices,
    },
    201,
  );
}

async function handleLogin(request, env) {
  const secret = requireJwtSecret(env);
  const body = await request.json().catch(() => ({}));
  const email = String(body.email || "").trim().toLowerCase();
  const password = String(body.password || "");
  const user = await env.DB.prepare(
    "SELECT id, email, display_name, password_hash, created_at FROM users WHERE email = ?",
  )
    .bind(email)
    .first();

  if (!user || !(await verifyPassword(password, user.password_hash))) {
    return errResponse("Invalid email or password", 401);
  }

  const now = new Date().toISOString();
  const platform = String(body.platform || "unknown");
  const deviceName = String(body.device_name || `Sona ${platform}`);
  const deviceId = await upsertDevice(env.DB, user.id, body.device_id, platform, deviceName, now);

  const token = await signJwt({ sub: user.id, email: user.email, did: deviceId }, secret);
  const devices = await fetchDevices(env.DB, user.id);

  return jsonResponse({
    token,
    user: { id: user.id, email: user.email, display_name: user.display_name, created_at: user.created_at },
    device_id: deviceId,
    devices,
  });
}

async function handleRefresh(request, env) {
  const secret = requireJwtSecret(env);
  const auth = await getAuthClaims(request, env);
  if (!auth) return errResponse("Unauthorized", 401);
  const body = await request.json().catch(() => ({}));
  const deviceId = auth.deviceId || request.headers.get("x-device-id") || body.device_id || null;
  if (deviceId && !(await getActiveDevice(env.DB, auth.userId, deviceId))) {
    return errResponse("Device revoked", 401);
  }
  const user = await env.DB.prepare("SELECT email FROM users WHERE id = ?").bind(auth.userId).first();
  if (!user) return errResponse("User not found", 401);
  const payload = deviceId
    ? { sub: auth.userId, email: user.email, did: deviceId }
    : { sub: auth.userId, email: user.email };
  const token = await signJwt(payload, secret);
  return jsonResponse({ token });
}

async function handleDeleteDevice(request, env, deviceId) {
  const auth = await requireActiveAuth(request, env);
  if (auth.error) return auth.error;
  await env.DB.prepare("DELETE FROM devices WHERE id = ? AND user_id = ?").bind(deviceId, auth.userId).run();
  const devices = await fetchDevices(env.DB, auth.userId);
  return jsonResponse({ deleted: true, devices });
}

async function handleMe(request, env) {
  const auth = await requireActiveAuth(request, env);
  if (auth.error) return auth.error;
  const user = await env.DB.prepare("SELECT id, email, display_name, created_at FROM users WHERE id = ?")
    .bind(auth.userId)
    .first();
  if (!user) return errResponse("User not found", 401);
  const devices = await fetchDevices(env.DB, auth.userId);
  return jsonResponse({ user, devices });
}

async function requireActiveAuth(request, env, { allowQueryToken = false, trackId = null } = {}) {
  const secret = requireJwtSecret(env);
  const header = request.headers.get("authorization") || "";
  let token = header.replace(/^Bearer\s+/i, "").trim();
  if (!token && allowQueryToken) {
    const url = new URL(request.url);
    token = String(url.searchParams.get("t") || "").trim();
  }
  if (!token) {
    return { error: errResponse("Unauthorized", 401) };
  }
  const claims = await verifyJwt(token, secret);
  if (!claims?.sub) {
    return { error: errResponse("Unauthorized", 401) };
  }
  if (claims.tid && trackId !== null && String(claims.tid) !== String(trackId)) {
    return { error: errResponse("Forbidden", 403) };
  }
  if (claims.scope === "cloud_read" && !allowQueryToken) {
    return { error: errResponse("Forbidden: stream token cannot access this endpoint", 403) };
  }
  const deviceId = String(claims.did || "").trim();
  if (!deviceId) {
    return { error: errResponse("Unauthorized: missing device claim", 401) };
  }
  const active = await getActiveDevice(env.DB, claims.sub, deviceId);
  if (!active) {
    return { error: errResponse("Device revoked", 401) };
  }
  return { userId: claims.sub, deviceId, claims };
}

function decodeSonaMeta(raw) {
  if (!raw || typeof raw !== "string") return {};
  try {
    const pad = "=".repeat((4 - (raw.length % 4)) % 4);
    const b64 = (raw.trim() + pad).replace(/-/g, "+").replace(/_/g, "/");
    const bin = atob(b64);
    const bytes = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
    const parsed = JSON.parse(new TextDecoder().decode(bytes));
    return parsed && typeof parsed === "object" ? parsed : {};
  } catch {
    return {};
  }
}

function audioExtFromFormatOrMime(format, mimeType) {
  const fmt = String(format || "").trim().toLowerCase();
  const mime = String(mimeType || "").trim().toLowerCase();
  if (fmt === "flac" || mime.includes("flac")) return "flac";
  if (fmt === "mp3" || mime.includes("mpeg") || mime.includes("mp3")) return "mp3";
  if (fmt === "opus" || mime.includes("opus")) return "opus";
  if (fmt === "ogg" || mime.includes("ogg")) return "ogg";
  if (fmt === "m4a" || fmt === "aac" || fmt === "alac" || mime.includes("mp4") || mime.includes("aac") || mime.includes("m4a")) return "m4a";
  if (fmt === "wav" || mime.includes("wav")) return "wav";
  return "bin";
}

function parseRangeHeader(rangeHeader, totalSize) {
  if (!rangeHeader || totalSize <= 0) return null;
  const m = String(rangeHeader).trim().match(/^bytes=(\d*)-(\d*)$/i);
  if (!m) return null;
  const startStr = m[1];
  const endStr = m[2];
  if (startStr === "" && endStr === "") return null;

  let start;
  let end;
  if (startStr === "") {
    // Suffix byte-range-spec: bytes=-N
    const suffix = Number(endStr);
    if (!Number.isFinite(suffix) || suffix <= 0) return null;
    start = Math.max(0, totalSize - suffix);
    end = totalSize - 1;
  } else {
    start = Number(startStr);
    if (!Number.isFinite(start) || start < 0 || start >= totalSize) return null;
    if (endStr === "") {
      end = totalSize - 1;
    } else {
      end = Number(endStr);
      if (!Number.isFinite(end) || end < start) return null;
      end = Math.min(end, totalSize - 1);
    }
  }
  return { start, end };
}

async function getCloudQuota(db, userId) {
  const [userBytesRow, bucketBytesRow, userArtRow, bucketArtRow, countRow] = await Promise.all([
    db
      .prepare(
        `SELECT COALESCE(SUM(file_size_bytes), 0) AS used_bytes
         FROM (SELECT DISTINCT r2_key, file_size_bytes FROM cloud_tracks WHERE user_id = ? AND deleted_at IS NULL)`,
      )
      .bind(userId)
      .first(),
    db
      .prepare(
        `SELECT COALESCE(SUM(file_size_bytes), 0) AS used_bytes
         FROM (SELECT DISTINCT r2_key, file_size_bytes FROM cloud_tracks WHERE deleted_at IS NULL)`,
      )
      .first(),
    db
      .prepare(
        `SELECT COALESCE(SUM(artwork_size_bytes), 0) AS used_bytes
         FROM (SELECT DISTINCT artwork_r2_key, artwork_size_bytes FROM cloud_tracks WHERE user_id = ? AND deleted_at IS NULL AND artwork_r2_key IS NOT NULL)`,
      )
      .bind(userId)
      .first()
      .catch(() => ({ used_bytes: 0 })),
    db
      .prepare(
        `SELECT COALESCE(SUM(artwork_size_bytes), 0) AS used_bytes
         FROM (SELECT DISTINCT artwork_r2_key, artwork_size_bytes FROM cloud_tracks WHERE deleted_at IS NULL AND artwork_r2_key IS NOT NULL)`,
      )
      .first()
      .catch(() => ({ used_bytes: 0 })),
    db
      .prepare("SELECT COUNT(*) AS cnt FROM cloud_tracks WHERE user_id = ? AND deleted_at IS NULL")
      .bind(userId)
      .first(),
  ]);
  return {
    used_bytes: Number(userBytesRow?.used_bytes || 0) + Number(userArtRow?.used_bytes || 0),
    bucket_used_bytes: Number(bucketBytesRow?.used_bytes || 0) + Number(bucketArtRow?.used_bytes || 0),
    limit_bytes: CLOUD_QUOTA_LIMIT_BYTES,
    track_count: Number(countRow?.cnt || 0),
  };
}

function publicQuota(q) {
  return {
    used_bytes: q.used_bytes,
    limit_bytes: q.limit_bytes,
    track_count: q.track_count,
  };
}

async function handleCloudStreamToken(request, env) {
  const auth = await requireActiveAuth(request, env);
  if (auth.error) return auth.error;
  const secret = requireJwtSecret(env);
  const body = await request.json().catch(() => ({}));
  const trackId = body?.track_id ? String(body.track_id).trim() : "";
  const ttlSec = 45 * 60; // 45 minutes
  const expiresAt = new Date(Date.now() + ttlSec * 1000).toISOString();
  const payload = {
    sub: auth.userId,
    did: auth.deviceId,
    scope: "cloud_read",
    ...(trackId ? { tid: trackId } : {}),
  };
  const token = await signJwt(payload, secret, ttlSec);
  return jsonResponse({ token, expires_at: expiresAt });
}

async function handleCloudQuota(request, env) {
  const auth = await requireActiveAuth(request, env);
  if (auth.error) return auth.error;
  const quota = await getCloudQuota(env.DB, auth.userId);
  return jsonResponse(publicQuota(quota));
}

async function handleCloudUploadTrack(request, env, trackId) {
  const auth = await requireActiveAuth(request, env);
  if (auth.error) return auth.error;
  if (!env.MUSIC_BUCKET) return errResponse("Cloud storage bucket is not configured", 500);

  const cleanTrackId = String(trackId || "").trim();
  if (!cleanTrackId) return errResponse("Missing trackId", 400);

  const sha256 = String(request.headers.get("x-sona-sha256") || "").trim().toLowerCase();
  if (!/^[a-f0-9]{64}$/.test(sha256)) {
    return errResponse("Invalid or missing X-Sona-Sha256 header (expected 64 hex chars)", 400);
  }

  const contentLengthRaw = request.headers.get("content-length");
  const contentLength = contentLengthRaw !== null ? Number(contentLengthRaw) : NaN;
  if (!Number.isFinite(contentLength) || contentLength <= 0) {
    return errResponse("Valid Content-Length header is required", 411);
  }
  if (contentLength > CLOUD_MAX_FILE_BYTES) {
    await request.body?.cancel?.().catch(() => {});
    return errResponse("Файл превышает лимит 100 МБ", 413);
  }

  const meta = decodeSonaMeta(request.headers.get("x-sona-meta"));
  const mimeType = String(request.headers.get("content-type") || meta.mime_type || "application/octet-stream")
    .split(";")[0]
    .trim() || "application/octet-stream";
  const format = String(meta.format || "AUDIO").trim().toUpperCase().slice(0, 16) || "AUDIO";
  const title = String(meta.title || "").trim();
  const artist = String(meta.artist || "").trim();
  const album = String(meta.album || "").trim();
  const durationMs = Math.max(0, Math.round(Number(meta.duration_ms || 0) || 0));
  const sampleRate = meta.sample_rate != null ? Math.round(Number(meta.sample_rate)) || null : null;
  const bitDepth = meta.bit_depth != null ? Math.round(Number(meta.bit_depth)) || null : null;
  const bitrateKbps = meta.bitrate_kbps != null ? Math.round(Number(meta.bitrate_kbps)) || null : null;

  const existingForTrack = await env.DB
    .prepare("SELECT r2_key, artwork_r2_key, artwork_size_bytes FROM cloud_tracks WHERE user_id = ? AND track_id = ?")
    .bind(auth.userId, cleanTrackId)
    .first();

  const dup = await env.DB
    .prepare(
      "SELECT r2_key, file_size_bytes, mime_type, artwork_r2_key, artwork_size_bytes FROM cloud_tracks WHERE user_id = ? AND sha256 = ? AND deleted_at IS NULL LIMIT 1",
    )
    .bind(auth.userId, sha256)
    .first();

  let r2Key;
  let storedSize;
  let storedMime;
  let artworkR2Key = existingForTrack?.artwork_r2_key || dup?.artwork_r2_key || null;
  let artworkSizeBytes = artworkR2Key
    ? Number(existingForTrack?.artwork_size_bytes || dup?.artwork_size_bytes || 0)
    : 0;
  let deduplicated = false;

  if (dup) {
    deduplicated = true;
    r2Key = dup.r2_key;
    storedSize = Number(dup.file_size_bytes || contentLength);
    storedMime = dup.mime_type || mimeType;
    await request.body?.cancel?.().catch(() => {});
  } else {
    const quota = await getCloudQuota(env.DB, auth.userId);
    if (
      quota.used_bytes + contentLength > CLOUD_QUOTA_LIMIT_BYTES ||
      quota.bucket_used_bytes + contentLength > CLOUD_QUOTA_LIMIT_BYTES
    ) {
      await request.body?.cancel?.().catch(() => {});
      return errResponse(
        "Превышен лимит облачного хранилища (5.5 ГБ). Удалите ненужные треки из облака.",
        507,
      );
    }

    const ext = audioExtFromFormatOrMime(format, mimeType);
    r2Key = `users/${auth.userId}/audio/${sha256}.${ext}`;
    storedMime = mimeType;

    let putObj;
    try {
      putObj = await env.MUSIC_BUCKET.put(r2Key, request.body, {
        httpMetadata: { contentType: storedMime },
        sha256,
        customMetadata: { userId: auth.userId, trackId: cleanTrackId },
      });
    } catch (e) {
      const msg = String(e || "");
      if (msg.toLowerCase().includes("checksum") || msg.toLowerCase().includes("sha")) {
        return errResponse("SHA-256 checksum mismatch", 400);
      }
      throw e;
    }

    storedSize = Number(putObj?.size ?? contentLength);
    if (storedSize > CLOUD_MAX_FILE_BYTES) {
      await env.MUSIC_BUCKET.delete(r2Key).catch(() => {});
      return errResponse("Файл превышает лимит 100 МБ", 413);
    }
  }

  const now = new Date().toISOString();
  await env.DB.prepare(
    `INSERT INTO cloud_tracks (
       user_id, track_id, sha256, r2_key, artwork_r2_key, artwork_size_bytes, file_size_bytes, mime_type,
       title, artist, album, duration_ms, format, sample_rate, bit_depth, bitrate_kbps,
       updated_at, deleted_at
     ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL)
     ON CONFLICT(user_id, track_id) DO UPDATE SET
       sha256 = excluded.sha256,
       r2_key = excluded.r2_key,
       artwork_r2_key = COALESCE(excluded.artwork_r2_key, cloud_tracks.artwork_r2_key),
       artwork_size_bytes = CASE
         WHEN excluded.artwork_size_bytes > 0 THEN excluded.artwork_size_bytes
         ELSE cloud_tracks.artwork_size_bytes
       END,
       file_size_bytes = excluded.file_size_bytes,
       mime_type = excluded.mime_type,
       title = excluded.title,
       artist = excluded.artist,
       album = excluded.album,
       duration_ms = excluded.duration_ms,
       format = excluded.format,
       sample_rate = excluded.sample_rate,
       bit_depth = excluded.bit_depth,
       bitrate_kbps = excluded.bitrate_kbps,
       updated_at = excluded.updated_at,
       deleted_at = NULL`,
  )
    .bind(
      auth.userId,
      cleanTrackId,
      sha256,
      r2Key,
      artworkR2Key,
      artworkSizeBytes,
      storedSize,
      storedMime,
      title,
      artist,
      album,
      durationMs,
      format,
      sampleRate,
      bitDepth,
      bitrateKbps,
      now,
    )
    .run();

  if (existingForTrack?.r2_key && existingForTrack.r2_key !== r2Key) {
    const refRow = await env.DB
      .prepare("SELECT COUNT(*) AS cnt FROM cloud_tracks WHERE r2_key = ? AND deleted_at IS NULL")
      .bind(existingForTrack.r2_key)
      .first();
    if (Number(refRow?.cnt || 0) === 0) {
      await env.MUSIC_BUCKET.delete(existingForTrack.r2_key).catch(() => {});
    }
  }

  const updatedQuota = await getCloudQuota(env.DB, auth.userId);
  return jsonResponse({
    track_id: cleanTrackId,
    sha256,
    r2_key: r2Key,
    file_size_bytes: storedSize,
    deduplicated,
    updated_at: now,
    quota: publicQuota(updatedQuota),
  });
}

async function handleCloudUploadArtwork(request, env, trackId) {
  const auth = await requireActiveAuth(request, env);
  if (auth.error) return auth.error;
  if (!env.MUSIC_BUCKET) return errResponse("Cloud storage bucket is not configured", 500);

  const cleanTrackId = String(trackId || "").trim();
  const row = await env.DB
    .prepare("SELECT sha256 FROM cloud_tracks WHERE user_id = ? AND track_id = ? AND deleted_at IS NULL")
    .bind(auth.userId, cleanTrackId)
    .first();
  if (!row) return errResponse("Cloud track not found", 404);

  const contentLength = Number(request.headers.get("content-length"));
  if (!Number.isFinite(contentLength) || contentLength <= 0) {
    return errResponse("Valid Content-Length header is required", 411);
  }
  if (contentLength > CLOUD_MAX_ARTWORK_BYTES) {
    await request.body?.cancel?.().catch(() => {});
    return errResponse("Обложка превышает лимит 512 КБ", 413);
  }

  const quota = await getCloudQuota(env.DB, auth.userId);
  if (
    quota.used_bytes + contentLength > CLOUD_QUOTA_LIMIT_BYTES ||
    quota.bucket_used_bytes + contentLength > CLOUD_QUOTA_LIMIT_BYTES
  ) {
    await request.body?.cancel?.().catch(() => {});
    return errResponse(
      "Превышен лимит облачного хранилища (5.5 ГБ). Удалите ненужные треки из облака.",
      507,
    );
  }

  const artKey = `users/${auth.userId}/art/${row.sha256}.jpg`;
  const contentType = String(request.headers.get("content-type") || "image/jpeg").split(";")[0].trim() || "image/jpeg";
  const putObj = await env.MUSIC_BUCKET.put(artKey, request.body, {
    httpMetadata: { contentType },
    customMetadata: { userId: auth.userId, trackId: cleanTrackId },
  });
  const storedArtSize = Number(putObj?.size ?? contentLength);
  if (storedArtSize > CLOUD_MAX_ARTWORK_BYTES) {
    await env.MUSIC_BUCKET.delete(artKey).catch(() => {});
    return errResponse("Обложка превышает лимит 512 КБ", 413);
  }

  const now = new Date().toISOString();
  await env.DB
    .prepare("UPDATE cloud_tracks SET artwork_r2_key = ?, artwork_size_bytes = ?, updated_at = ? WHERE user_id = ? AND (track_id = ? OR artwork_r2_key = ?)")
    .bind(artKey, storedArtSize, now, auth.userId, cleanTrackId, artKey)
    .run();

  return jsonResponse({ track_id: cleanTrackId, artwork_r2_key: artKey, artwork_size_bytes: storedArtSize, updated_at: now });
}

async function handleCloudStreamTrack(request, env, trackId) {
  const cleanTrackId = String(trackId || "").trim();
  const auth = await requireActiveAuth(request, env, { allowQueryToken: true, trackId: cleanTrackId });
  if (auth.error) return auth.error;
  if (!env.MUSIC_BUCKET) return errResponse("Cloud storage bucket is not configured", 500);

  const row = await env.DB
    .prepare("SELECT r2_key, file_size_bytes, mime_type FROM cloud_tracks WHERE user_id = ? AND track_id = ? AND deleted_at IS NULL")
    .bind(auth.userId, cleanTrackId)
    .first();
  if (!row) return errResponse("Cloud track not found", 404);

  const mimeType = row.mime_type || "application/octet-stream";

  if (request.method === "HEAD") {
    const head = await env.MUSIC_BUCKET.head(row.r2_key);
    if (!head) return errResponse("Audio object not found", 404);
    const totalSize = Number(head.size ?? row.file_size_bytes ?? 0);
    const headers = {
      ...CORS_HEADERS,
      "Accept-Ranges": "bytes",
      "Content-Length": String(totalSize),
      "Content-Type": head.httpMetadata?.contentType || mimeType,
      "Cache-Control": "private, max-age=3600",
    };
    if (head.httpEtag) headers["ETag"] = head.httpEtag;
    return new Response(null, { status: 200, headers });
  }

  const rangeHeader = request.headers.get("range");
  if (rangeHeader) {
    let totalSize = Number(row.file_size_bytes || 0);
    if (totalSize <= 0) {
      const head = await env.MUSIC_BUCKET.head(row.r2_key);
      if (!head) return errResponse("Audio object not found", 404);
      totalSize = Number(head.size || 0);
    }
    const parsed = parseRangeHeader(rangeHeader, totalSize);
    if (!parsed) {
      return new Response(null, {
        status: 416,
        headers: {
          ...CORS_HEADERS,
          "Content-Range": `bytes */${totalSize}`,
          "Accept-Ranges": "bytes",
        },
      });
    }
    const length = parsed.end - parsed.start + 1;
    const obj = await env.MUSIC_BUCKET.get(row.r2_key, {
      range: { offset: parsed.start, length },
    });
    if (!obj) return errResponse("Audio object not found", 404);
    const headers = {
      ...CORS_HEADERS,
      "Accept-Ranges": "bytes",
      "Content-Range": `bytes ${parsed.start}-${parsed.end}/${totalSize}`,
      "Content-Length": String(length),
      "Content-Type": obj.httpMetadata?.contentType || mimeType,
      "Cache-Control": "private, max-age=3600",
    };
    if (obj.httpEtag) headers["ETag"] = obj.httpEtag;
    return new Response(obj.body, { status: 206, headers });
  }

  const obj = await env.MUSIC_BUCKET.get(row.r2_key);
  if (!obj) return errResponse("Audio object not found", 404);

  const ifNoneMatch = request.headers.get("if-none-match");
  if (ifNoneMatch && obj.httpEtag && ifNoneMatch === obj.httpEtag) {
    await obj.body?.cancel?.().catch(() => {});
    return new Response(null, {
      status: 304,
      headers: {
        ...CORS_HEADERS,
        ETag: obj.httpEtag,
        "Cache-Control": "private, max-age=3600",
      },
    });
  }

  const totalSize = Number(obj.size ?? row.file_size_bytes ?? 0);
  const headers = {
    ...CORS_HEADERS,
    "Accept-Ranges": "bytes",
    "Content-Length": String(totalSize),
    "Content-Type": obj.httpMetadata?.contentType || mimeType,
    "Cache-Control": "private, max-age=3600",
  };
  if (obj.httpEtag) headers["ETag"] = obj.httpEtag;
  return new Response(obj.body, { status: 200, headers });
}

async function handleCloudGetArtwork(request, env, trackId) {
  const cleanTrackId = String(trackId || "").trim();
  const auth = await requireActiveAuth(request, env, { allowQueryToken: true, trackId: cleanTrackId });
  if (auth.error) return auth.error;
  if (!env.MUSIC_BUCKET) return errResponse("Cloud storage bucket is not configured", 500);

  const row = await env.DB
    .prepare("SELECT artwork_r2_key FROM cloud_tracks WHERE user_id = ? AND track_id = ? AND deleted_at IS NULL")
    .bind(auth.userId, cleanTrackId)
    .first();
  if (!row?.artwork_r2_key) return errResponse("Artwork not found", 404);

  const obj = await env.MUSIC_BUCKET.get(row.artwork_r2_key);
  if (!obj) return errResponse("Artwork not found", 404);

  const headers = {
    ...CORS_HEADERS,
    "Content-Type": obj.httpMetadata?.contentType || "image/jpeg",
    "Cache-Control": "private, max-age=86400",
  };
  if (obj.httpEtag) headers["ETag"] = obj.httpEtag;
  return new Response(obj.body, { status: 200, headers });
}

async function handleCloudDeleteTrack(request, env, trackId) {
  const auth = await requireActiveAuth(request, env);
  if (auth.error) return auth.error;
  if (!env.MUSIC_BUCKET) return errResponse("Cloud storage bucket is not configured", 500);

  const cleanTrackId = String(trackId || "").trim();
  const row = await env.DB
    .prepare("SELECT r2_key, artwork_r2_key FROM cloud_tracks WHERE user_id = ? AND track_id = ? AND deleted_at IS NULL")
    .bind(auth.userId, cleanTrackId)
    .first();

  if (!row) {
    const quota = await getCloudQuota(env.DB, auth.userId);
    return jsonResponse({ deleted: false, track_id: cleanTrackId, quota: publicQuota(quota) });
  }

  const now = new Date().toISOString();
  await env.DB
    .prepare("UPDATE cloud_tracks SET deleted_at = ?, updated_at = ? WHERE user_id = ? AND track_id = ?")
    .bind(now, now, auth.userId, cleanTrackId)
    .run();

  const refAudio = await env.DB
    .prepare("SELECT COUNT(*) AS cnt FROM cloud_tracks WHERE r2_key = ? AND deleted_at IS NULL")
    .bind(row.r2_key)
    .first();
  if (Number(refAudio?.cnt || 0) === 0) {
    await env.MUSIC_BUCKET.delete(row.r2_key).catch(() => {});
  }

  if (row.artwork_r2_key) {
    const refArt = await env.DB
      .prepare("SELECT COUNT(*) AS cnt FROM cloud_tracks WHERE artwork_r2_key = ? AND deleted_at IS NULL")
      .bind(row.artwork_r2_key)
      .first();
    if (Number(refArt?.cnt || 0) === 0) {
      await env.MUSIC_BUCKET.delete(row.artwork_r2_key).catch(() => {});
    }
  }

  const quota = await getCloudQuota(env.DB, auth.userId);
  return jsonResponse({ deleted: true, track_id: cleanTrackId, quota: publicQuota(quota) });
}

async function handleDeltaSync(request, env) {
  const auth = await requireActiveAuth(request, env);
  if (auth.error) return auth.error;
  const userId = auth.userId;

  const body = await request.json().catch(() => ({}));
  const deviceId = auth.deviceId;
  const activeDevice = await getActiveDevice(env.DB, userId, deviceId);
  if (!activeDevice) {
    return errResponse("Device revoked", 401);
  }
  const favoritesIn = Array.isArray(body.favorites) ? body.favorites : [];
  const playlistsIn = Array.isArray(body.playlists) ? body.playlists : [];
  const playlistTracksIn = Array.isArray(body.playlist_tracks) ? body.playlist_tracks : [];
  const playHistoryIn = Array.isArray(body.play_history) ? body.play_history : [];
  const libraryTracksIn = Array.isArray(body.library_tracks) ? body.library_tracks : [];
  const settingsIn = Array.isArray(body.settings) ? body.settings : [];

  if (
    favoritesIn.length > MAX_DELTA_FAVORITES ||
    playlistsIn.length > MAX_DELTA_PLAYLISTS ||
    playlistTracksIn.length > MAX_DELTA_PLAYLIST_TRACKS ||
    playHistoryIn.length > MAX_DELTA_HISTORY ||
    libraryTracksIn.length > MAX_DELTA_LIBRARY_TRACKS ||
    settingsIn.length > MAX_DELTA_SETTINGS ||
    favoritesIn.length + playlistsIn.length + playlistTracksIn.length + playHistoryIn.length + libraryTracksIn.length + settingsIn.length > MAX_DELTA_TOTAL_STMTS
  ) {
    return errResponse("Sync payload exceeds batch size limit", 413);
  }

  const since = body.since || "1970-01-01T00:00:00.000Z";
  const now = new Date().toISOString();
  const stmts = [];

  if (deviceId && body.platform && activeDevice) {
    const lastSeenMs = Date.parse(activeDevice.last_seen_at || "") || 0;
    if (Date.now() - lastSeenMs >= DEVICE_HEARTBEAT_MIN_MS) {
      stmts.push(
        env.DB.prepare(
          `UPDATE devices SET platform = ?, device_name = ?, last_seen_at = ?
           WHERE id = ? AND user_id = ?`,
        ).bind(body.platform, body.device_name || `Sona ${body.platform}`, now, deviceId, userId),
      );
    }
  }

function sanitizeArtworkUrl(url) {
  if (typeof url !== "string") return null;
  const trimmed = url.trim();
  return /^https?:\/\//i.test(trimmed) ? trimmed : null;
}

function sanitizeArtist(artist) {
  if (typeof artist !== "string") return "";
  const trimmed = artist.trim();
  if (/^\d{1,2}:\d{2}(?::\d{2})?$/.test(trimmed)) return "";
  return trimmed;
}

function isBenchmarkTrack(item) {
  const id = String(item?.track_id || "");
  const artist = String(item?.artist || "");
  const album = String(item?.album || "");
  const title = String(item?.title || "");
  return (
    id.startsWith("bench_") ||
    artist === "Sona Audio Lab" ||
    album === "Benchmark Suite" ||
    title.startsWith("Bench Track ")
  );
}

  for (const fav of body.favorites || []) {
    stmts.push(
      env.DB.prepare(
        `INSERT INTO favorites (user_id, track_id, title, artist, album, duration_ms, format, artwork_url, updated_at, deleted_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
         ON CONFLICT(user_id, track_id) DO UPDATE SET
           title = CASE WHEN excluded.title != '' AND excluded.title != 'Track' THEN excluded.title ELSE favorites.title END,
           artist = CASE WHEN excluded.artist != '' AND excluded.artist != 'Unknown Artist' THEN excluded.artist ELSE favorites.artist END,
           album = CASE WHEN excluded.album != '' AND excluded.album != 'Album' THEN excluded.album ELSE favorites.album END,
           duration_ms = CASE WHEN excluded.duration_ms > 0 THEN excluded.duration_ms ELSE favorites.duration_ms END,
           format = CASE WHEN excluded.format != '' THEN excluded.format ELSE favorites.format END,
           artwork_url = COALESCE(excluded.artwork_url, favorites.artwork_url),
           updated_at = excluded.updated_at,
           deleted_at = excluded.deleted_at
         WHERE excluded.updated_at >= favorites.updated_at`,
      ).bind(
        userId,
        fav.track_id,
        fav.title || "",
        sanitizeArtist(fav.artist),
        fav.album || "",
        fav.duration_ms || 0,
        fav.format || "OPUS",
        sanitizeArtworkUrl(fav.artwork_url),
        fav.updated_at || now,
        fav.deleted_at || null,
      ),
    );
  }

  for (const pl of body.playlists || []) {
    stmts.push(
      env.DB.prepare(
        `INSERT INTO playlists (id, user_id, name, updated_at, deleted_at)
         VALUES (?, ?, ?, ?, ?)
         ON CONFLICT(user_id, id) DO UPDATE SET
           name = excluded.name, updated_at = excluded.updated_at, deleted_at = excluded.deleted_at
         WHERE excluded.updated_at >= playlists.updated_at`,
      ).bind(pl.id, userId, pl.name, pl.updated_at || now, pl.deleted_at || null),
    );
  }

  for (const pt of body.playlist_tracks || []) {
    stmts.push(
      env.DB.prepare(
        `INSERT INTO playlist_tracks (
           playlist_id, track_id, user_id, position,
           title, artist, album, duration_ms, artwork_url, source_type, format,
           updated_at, deleted_at
         )
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
         ON CONFLICT(user_id, playlist_id, track_id) DO UPDATE SET
           position = excluded.position,
           title = CASE WHEN excluded.title != '' THEN excluded.title ELSE playlist_tracks.title END,
           artist = CASE WHEN excluded.artist != '' THEN excluded.artist ELSE playlist_tracks.artist END,
           album = CASE WHEN excluded.album != '' THEN excluded.album ELSE playlist_tracks.album END,
           duration_ms = CASE WHEN excluded.duration_ms > 0 THEN excluded.duration_ms ELSE playlist_tracks.duration_ms END,
           artwork_url = COALESCE(excluded.artwork_url, playlist_tracks.artwork_url),
           source_type = CASE WHEN excluded.source_type != '' THEN excluded.source_type ELSE playlist_tracks.source_type END,
           format = CASE WHEN excluded.format != '' THEN excluded.format ELSE playlist_tracks.format END,
           updated_at = excluded.updated_at,
           deleted_at = excluded.deleted_at
         WHERE excluded.updated_at >= playlist_tracks.updated_at`,
      ).bind(
        pt.playlist_id,
        pt.track_id,
        userId,
        pt.position || 0,
        pt.title || "",
        sanitizeArtist(pt.artist),
        pt.album || "",
        pt.duration_ms || 0,
        sanitizeArtworkUrl(pt.artwork_url),
        pt.source_type || "online",
        pt.format || "OPUS",
        pt.updated_at || now,
        pt.deleted_at || null,
      ),
    );
  }

  for (const h of body.play_history || []) {
    stmts.push(
      env.DB.prepare(
        `INSERT INTO play_history (
           id, user_id, track_id, played_at, position_ms,
           title, artist, album, duration_ms, artwork_url, source_type, format,
           updated_at, deleted_at
         )
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
         ON CONFLICT(user_id, id) DO UPDATE SET
           played_at = excluded.played_at,
           position_ms = excluded.position_ms,
           title = CASE WHEN excluded.title != '' THEN excluded.title ELSE play_history.title END,
           artist = CASE WHEN excluded.artist != '' THEN excluded.artist ELSE play_history.artist END,
           album = CASE WHEN excluded.album != '' THEN excluded.album ELSE play_history.album END,
           duration_ms = CASE WHEN excluded.duration_ms > 0 THEN excluded.duration_ms ELSE play_history.duration_ms END,
           artwork_url = COALESCE(excluded.artwork_url, play_history.artwork_url),
           source_type = CASE WHEN excluded.source_type != '' THEN excluded.source_type ELSE play_history.source_type END,
           format = CASE WHEN excluded.format != '' THEN excluded.format ELSE play_history.format END,
           updated_at = excluded.updated_at,
           deleted_at = excluded.deleted_at
         WHERE excluded.updated_at >= play_history.updated_at`,
      ).bind(
        h.id,
        userId,
        h.track_id,
        h.played_at || now,
        h.position_ms || 0,
        h.title || "",
        sanitizeArtist(h.artist),
        h.album || "",
        h.duration_ms || 0,
        sanitizeArtworkUrl(h.artwork_url),
        h.source_type || "online",
        h.format || "OPUS",
        h.updated_at || now,
        h.deleted_at || null,
      ),
    );
  }

  for (const lt of libraryTracksIn) {
    const trackId = String(lt?.track_id || "").trim();
    if (!trackId || isBenchmarkTrack(lt)) continue;
    const updatedAt = lt.updated_at || now;
    const addedAt = lt.added_at || updatedAt;
    stmts.push(
      env.DB.prepare(
        `INSERT INTO library_tracks (
           user_id, track_id, source_type, title, artist, album,
           duration_ms, artwork_url, format, added_at, updated_at, deleted_at
         )
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
         ON CONFLICT(user_id, track_id) DO UPDATE SET
           source_type = CASE WHEN excluded.source_type != '' THEN excluded.source_type ELSE library_tracks.source_type END,
           title = CASE WHEN excluded.title != '' AND excluded.title != 'Track' THEN excluded.title ELSE library_tracks.title END,
           artist = CASE WHEN excluded.artist != '' AND excluded.artist != 'Unknown Artist' THEN excluded.artist ELSE library_tracks.artist END,
           album = CASE WHEN excluded.album != '' AND excluded.album != 'Album' THEN excluded.album ELSE library_tracks.album END,
           duration_ms = CASE WHEN excluded.duration_ms > 0 THEN excluded.duration_ms ELSE library_tracks.duration_ms END,
           artwork_url = COALESCE(excluded.artwork_url, library_tracks.artwork_url),
           format = CASE WHEN excluded.format != '' THEN excluded.format ELSE library_tracks.format END,
           added_at = CASE WHEN library_tracks.added_at != '' THEN library_tracks.added_at ELSE excluded.added_at END,
           updated_at = excluded.updated_at,
           deleted_at = excluded.deleted_at
         WHERE excluded.updated_at >= library_tracks.updated_at`,
      ).bind(
        userId,
        trackId,
        lt.source_type === "local" ? "local" : "online",
        String(lt.title || "").trim(),
        sanitizeArtist(lt.artist),
        String(lt.album || "").trim(),
        Math.max(0, Math.round(Number(lt.duration_ms || 0) || 0)),
        sanitizeArtworkUrl(lt.artwork_url),
        String(lt.format || "OPUS").trim() || "OPUS",
        addedAt,
        updatedAt,
        lt.deleted_at || null,
      ),
    );
  }

  if (body.playback_state) {
    const ps = body.playback_state;
    stmts.push(
      env.DB.prepare(
        `INSERT INTO playback_state (user_id, track_id, position_ms, queue_json, updated_at)
         VALUES (?, ?, ?, ?, ?)
         ON CONFLICT(user_id) DO UPDATE SET
           track_id = excluded.track_id, position_ms = excluded.position_ms,
           queue_json = excluded.queue_json, updated_at = excluded.updated_at
         WHERE excluded.updated_at >= playback_state.updated_at`,
      ).bind(userId, ps.track_id || null, ps.position_ms || 0, ps.queue_json || "[]", ps.updated_at || now),
    );
  }

  for (const s of body.settings || []) {
    stmts.push(
      env.DB.prepare(
        `INSERT INTO user_settings (user_id, key, value, updated_at)
         VALUES (?, ?, ?, ?)
         ON CONFLICT(user_id, key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at
         WHERE excluded.updated_at >= user_settings.updated_at`,
      ).bind(userId, s.key, String(s.value ?? ""), s.updated_at || now),
    );
  }

  if (stmts.length > 0) {
    await env.DB.batch(stmts);
  }

  const ltCursor = body.library_tracks_cursor && typeof body.library_tracks_cursor === "object"
    ? body.library_tracks_cursor
    : null;
  const ltCursorTs = ltCursor?.updated_at ? String(ltCursor.updated_at) : null;
  const ltCursorId = ltCursor?.track_id ? String(ltCursor.track_id) : "";

  const libraryTracksQuery = ltCursorTs
    ? env.DB.prepare(
        "SELECT track_id, source_type, title, artist, album, duration_ms, artwork_url, format, added_at, updated_at, deleted_at FROM library_tracks WHERE user_id = ? AND (updated_at > ? OR (updated_at = ? AND track_id > ?)) ORDER BY updated_at ASC, track_id ASC LIMIT 501",
      ).bind(userId, ltCursorTs, ltCursorTs, ltCursorId)
    : env.DB.prepare(
        "SELECT track_id, source_type, title, artist, album, duration_ms, artwork_url, format, added_at, updated_at, deleted_at FROM library_tracks WHERE user_id = ? AND updated_at > ? ORDER BY updated_at ASC, track_id ASC LIMIT 501",
      ).bind(userId, since);

  const [favorites, playlists, playlistTracks, playHistory, libraryTracksRaw, playbackState, settings, cloudTracks, devices] = await Promise.all([
    env.DB.prepare("SELECT track_id, title, artist, album, duration_ms, format, artwork_url, updated_at, deleted_at FROM favorites WHERE user_id = ? AND updated_at > ?")
      .bind(userId, since)
      .all(),
    env.DB.prepare("SELECT id, name, updated_at, deleted_at FROM playlists WHERE user_id = ? AND updated_at > ?")
      .bind(userId, since)
      .all(),
    env.DB.prepare("SELECT playlist_id, track_id, position, title, artist, album, duration_ms, artwork_url, source_type, format, updated_at, deleted_at FROM playlist_tracks WHERE user_id = ? AND updated_at > ?")
      .bind(userId, since)
      .all(),
    env.DB.prepare("SELECT id, track_id, played_at, position_ms, title, artist, album, duration_ms, artwork_url, source_type, format, updated_at, deleted_at FROM play_history WHERE user_id = ? AND updated_at > ? ORDER BY played_at DESC LIMIT 200")
      .bind(userId, since)
      .all(),
    libraryTracksQuery.all().catch(() => ({ results: [] })),
    env.DB.prepare("SELECT track_id, position_ms, queue_json, updated_at FROM playback_state WHERE user_id = ? AND updated_at > ?")
      .bind(userId, since)
      .first(),
    env.DB.prepare("SELECT key, value, updated_at FROM user_settings WHERE user_id = ? AND updated_at > ?")
      .bind(userId, since)
      .all(),
    env.DB.prepare("SELECT track_id, sha256, r2_key, artwork_r2_key, file_size_bytes, mime_type, title, artist, album, duration_ms, format, sample_rate, bit_depth, bitrate_kbps, updated_at, deleted_at FROM cloud_tracks WHERE user_id = ? AND updated_at > ?")
      .bind(userId, since)
      .all()
      .catch(() => ({ results: [] })),
    fetchDevices(env.DB, userId),
  ]);

  const rawLt = libraryTracksRaw.results || [];
  const hasMore = rawLt.length > 500;
  const pageLt = hasMore ? rawLt.slice(0, 500) : rawLt;
  const nextCursor = hasMore && pageLt.length > 0
    ? { updated_at: pageLt[pageLt.length - 1].updated_at, track_id: pageLt[pageLt.length - 1].track_id }
    : null;

  return jsonResponse({
    server_time: now,
    favorites: favorites.results || [],
    playlists: playlists.results || [],
    playlist_tracks: playlistTracks.results || [],
    play_history: playHistory.results || [],
    library_tracks: pageLt,
    has_more: hasMore,
    next_cursor: nextCursor,
    playback_state: playbackState || null,
    settings: settings.results || [],
    cloud_tracks: cloudTracks.results || [],
    devices,
  });
}

export default {
  async fetch(request, env) {
    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: CORS_HEADERS });
    }
    const url = new URL(request.url);
    const path = url.pathname;

    if (request.method === "GET" && path === "/health") {
      return jsonResponse({
        status: "ok",
        service: "sona-sync",
        runtime: "cloudflare-workers-d1-r2",
        version: "0.6.3",
      });
    }

    try {
      if (path.startsWith("/api/v1/auth/")) {
        const persistToD1 = request.method !== "GET";
        const rl = await checkAuthRateLimit(request, env, { persistToD1 });
        if (!rl.allowed) {
          return jsonResponse(
            { error: "Too many authentication requests. Please retry later." },
            429,
            { "Retry-After": String(rl.retryAfter) },
          );
        }
      }
      const clientIp = getClientIp(request);
      if (request.method === "PUT" && (path.startsWith("/api/v1/cloud/tracks/") || path.startsWith("/api/v1/cloud/artwork/"))) {
        const rl = checkMemRateLimit(`cloud_put:${clientIp}`, CLOUD_UPLOAD_RATE_LIMIT_MAX);
        if (!rl.allowed) {
          return jsonResponse({ error: "Too many cloud uploads. Please retry later." }, 429, { "Retry-After": String(rl.retryAfter) });
        }
      }
      if (request.method === "DELETE" && path.startsWith("/api/v1/cloud/tracks/")) {
        const rl = checkMemRateLimit(`cloud_del:${clientIp}`, CLOUD_DELETE_RATE_LIMIT_MAX);
        if (!rl.allowed) {
          return jsonResponse({ error: "Too many cloud deletions. Please retry later." }, 429, { "Retry-After": String(rl.retryAfter) });
        }
      }
      if ((request.method === "GET" || request.method === "HEAD") && (path.startsWith("/api/v1/cloud/tracks/") || path.startsWith("/api/v1/cloud/artwork/"))) {
        const rl = checkMemRateLimit(`cloud_get:${clientIp}`, CLOUD_STREAM_RATE_LIMIT_MAX);
        if (!rl.allowed) {
          return jsonResponse({ error: "Too many streaming requests. Please retry later." }, 429, { "Retry-After": String(rl.retryAfter) });
        }
      }
      if (request.method === "POST" && path === "/api/v1/sync/delta") {
        const rl = checkMemRateLimit(`sync:${clientIp}`, SYNC_RATE_LIMIT_MAX);
        if (!rl.allowed) {
          return jsonResponse({ error: "Too many sync requests. Please retry later." }, 429, { "Retry-After": String(rl.retryAfter) });
        }
      }
      if (request.method === "POST" && path === "/api/v1/auth/register") return await handleRegister(request, env);
      if (request.method === "POST" && path === "/api/v1/auth/login") return await handleLogin(request, env);
      if (request.method === "POST" && path === "/api/v1/auth/refresh") return await handleRefresh(request, env);
      if (request.method === "GET" && path === "/api/v1/auth/me") return await handleMe(request, env);
      if (request.method === "POST" && path === "/api/v1/sync/delta") return await handleDeltaSync(request, env);
      if (request.method === "POST" && path === "/api/v1/cloud/stream-token") return await handleCloudStreamToken(request, env);
      if (request.method === "GET" && path === "/api/v1/cloud/quota") return await handleCloudQuota(request, env);
      const streamMatch = path.match(/^\/api\/v1\/cloud\/tracks\/([^/]+)\/stream$/);
      if ((request.method === "GET" || request.method === "HEAD") && streamMatch) {
        const trackId = safeDecodeParam(streamMatch[1]);
        if (trackId === null) return errResponse("Invalid URL encoding", 400);
        return await handleCloudStreamTrack(request, env, trackId);
      }
      const cloudTrackMatch = path.match(/^\/api\/v1\/cloud\/tracks\/([^/]+)$/);
      if (request.method === "PUT" && cloudTrackMatch) {
        const trackId = safeDecodeParam(cloudTrackMatch[1]);
        if (trackId === null) return errResponse("Invalid URL encoding", 400);
        return await handleCloudUploadTrack(request, env, trackId);
      }
      if (request.method === "DELETE" && cloudTrackMatch) {
        const trackId = safeDecodeParam(cloudTrackMatch[1]);
        if (trackId === null) return errResponse("Invalid URL encoding", 400);
        return await handleCloudDeleteTrack(request, env, trackId);
      }
      const artMatch = path.match(/^\/api\/v1\/cloud\/artwork\/([^/]+)$/);
      if (request.method === "PUT" && artMatch) {
        const trackId = safeDecodeParam(artMatch[1]);
        if (trackId === null) return errResponse("Invalid URL encoding", 400);
        return await handleCloudUploadArtwork(request, env, trackId);
      }
      if (request.method === "GET" && artMatch) {
        const trackId = safeDecodeParam(artMatch[1]);
        if (trackId === null) return errResponse("Invalid URL encoding", 400);
        return await handleCloudGetArtwork(request, env, trackId);
      }
      const delMatch = path.match(/^\/api\/v1\/devices\/([^/]+)$/);
      if (request.method === "DELETE" && delMatch) {
        const deviceId = safeDecodeParam(delMatch[1]);
        if (deviceId === null) return errResponse("Invalid URL encoding", 400);
        return await handleDeleteDevice(request, env, deviceId);
      }
      return errResponse("Not found", 404);
    } catch (e) {
      if (e instanceof ConfigError) {
        return errResponse(e.message, 500);
      }
      console.error(JSON.stringify({ level: "error", path, message: String(e) }));
      return errResponse("Internal server error", 500);
    }
  },
};
