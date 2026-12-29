/**
 * Sona Delta-Sync API — Cloudflare Workers + D1 (100% Free Tier, zero cold starts)
 * Zero external dependencies: uses pure Web Crypto (PBKDF2-SHA256 + HMAC-SHA256 JWT).
 */

const CORS_HEADERS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, POST, DELETE, OPTIONS",
  "Access-Control-Allow-Headers": "Content-Type, Authorization",
};

const AUTH_RATE_LIMIT_MAX = 20;
const AUTH_RATE_LIMIT_WINDOW_MS = 5 * 60 * 1000;
const memRateLimits = new Map();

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

async function checkAuthRateLimit(request, env) {
  const ip =
    request.headers.get("cf-connecting-ip") ||
    request.headers.get("x-forwarded-for")?.split(",")[0]?.trim() ||
    "unknown";
  const key = `auth:${ip}`;
  const now = Date.now();

  // Fast in-isolate window check
  const local = memRateLimits.get(key);
  if (local && now - local.windowStart < AUTH_RATE_LIMIT_WINDOW_MS) {
    if (local.count >= AUTH_RATE_LIMIT_MAX) {
      const retrySec = Math.ceil((AUTH_RATE_LIMIT_WINDOW_MS - (now - local.windowStart)) / 1000);
      return { allowed: false, retryAfter: retrySec };
    }
    local.count += 1;
  } else {
    memRateLimits.set(key, { count: 1, windowStart: now });
  }

  // Persistent D1 counter (best-effort if table exists)
  if (env?.DB) {
    try {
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

async function signJwt(payload, secret) {
  const enc = new TextEncoder();
  const header = toBase64Url(enc.encode(JSON.stringify({ alg: "HS256", typ: "JWT" })));
  const now = Math.floor(Date.now() / 1000);
  const full = { ...payload, iat: now, exp: now + 60 * 60 * 24 * 30 };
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
  const userId = await getAuthUserId(request, env);
  if (!userId) return errResponse("Unauthorized", 401);
  await env.DB.prepare("DELETE FROM devices WHERE id = ? AND user_id = ?").bind(deviceId, userId).run();
  const devices = await fetchDevices(env.DB, userId);
  return jsonResponse({ deleted: true, devices });
}

async function handleMe(request, env) {
  const userId = await getAuthUserId(request, env);
  if (!userId) return errResponse("Unauthorized", 401);
  const user = await env.DB.prepare("SELECT id, email, display_name, created_at FROM users WHERE id = ?")
    .bind(userId)
    .first();
  if (!user) return errResponse("User not found", 401);
  const devices = await fetchDevices(env.DB, userId);
  return jsonResponse({ user, devices });
}

async function handleDeltaSync(request, env) {
  const auth = await getAuthClaims(request, env);
  if (!auth) return errResponse("Unauthorized", 401);
  const userId = auth.userId;

  const body = await request.json().catch(() => ({}));
  const deviceId = auth.deviceId || body.device_id || null;
  let activeDevice = null;
  if (deviceId) {
    activeDevice = await getActiveDevice(env.DB, userId, deviceId);
    if (!activeDevice) {
      return errResponse("Device revoked", 401);
    }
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

  for (const fav of body.favorites || []) {
    stmts.push(
      env.DB.prepare(
        `INSERT INTO favorites (user_id, track_id, title, artist, album, duration_ms, format, artwork_url, updated_at, deleted_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
         ON CONFLICT(user_id, track_id) DO UPDATE SET
           title = excluded.title, artist = excluded.artist, album = excluded.album,
           duration_ms = excluded.duration_ms, format = excluded.format,
           artwork_url = excluded.artwork_url, updated_at = excluded.updated_at,
           deleted_at = excluded.deleted_at
         WHERE excluded.updated_at >= favorites.updated_at`,
      ).bind(
        userId,
        fav.track_id,
        fav.title || "",
        fav.artist || "",
        fav.album || "",
        fav.duration_ms || 0,
        fav.format || "OPUS",
        fav.artwork_url || null,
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
        pt.artist || "",
        pt.album || "",
        pt.duration_ms || 0,
        pt.artwork_url || null,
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
        h.artist || "",
        h.album || "",
        h.duration_ms || 0,
        h.artwork_url || null,
        h.source_type || "online",
        h.format || "OPUS",
        h.updated_at || now,
        h.deleted_at || null,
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

  const [favorites, playlists, playlistTracks, playHistory, playbackState, settings, devices] = await Promise.all([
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
    env.DB.prepare("SELECT track_id, position_ms, queue_json, updated_at FROM playback_state WHERE user_id = ? AND updated_at > ?")
      .bind(userId, since)
      .first(),
    env.DB.prepare("SELECT key, value, updated_at FROM user_settings WHERE user_id = ? AND updated_at > ?")
      .bind(userId, since)
      .all(),
    fetchDevices(env.DB, userId),
  ]);

  return jsonResponse({
    server_time: now,
    favorites: favorites.results || [],
    playlists: playlists.results || [],
    playlist_tracks: playlistTracks.results || [],
    play_history: playHistory.results || [],
    playback_state: playbackState || null,
    settings: settings.results || [],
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
        runtime: "cloudflare-workers-d1",
        version: "0.4.0",
      });
    }

    try {
      if (path.startsWith("/api/v1/auth/")) {
        const rl = await checkAuthRateLimit(request, env);
        if (!rl.allowed) {
          return jsonResponse(
            { error: "Too many authentication requests. Please retry later." },
            429,
            { "Retry-After": String(rl.retryAfter) },
          );
        }
      }
      if (request.method === "POST" && path === "/api/v1/auth/register") return await handleRegister(request, env);
      if (request.method === "POST" && path === "/api/v1/auth/login") return await handleLogin(request, env);
      if (request.method === "POST" && path === "/api/v1/auth/refresh") return await handleRefresh(request, env);
      if (request.method === "GET" && path === "/api/v1/auth/me") return await handleMe(request, env);
      if (request.method === "POST" && path === "/api/v1/sync/delta") return await handleDeltaSync(request, env);
      const delMatch = path.match(/^\/api\/v1\/devices\/([^/]+)$/);
      if (request.method === "DELETE" && delMatch) return await handleDeleteDevice(request, env, decodeURIComponent(delMatch[1]));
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
