import test from "node:test";
import assert from "node:assert/strict";
import crypto from "node:crypto";
import worker from "../src/index.js";

const SECRET = "test-secret-key-for-sona-v05";
const QUOTA_LIMIT = 5_500_000_000; // 5.5 GB decimal
const MAX_FILE = 104857600; // 100 MiB

function sha256Hex(buf) {
  return crypto.createHash("sha256").update(buf).digest("hex");
}

function encodeMeta(obj) {
  return Buffer.from(JSON.stringify(obj), "utf8").toString("base64");
}

function createMockEnv() {
  const users = new Map();
  const devices = new Map();
  const cloudTracks = new Map(); // key: `${userId}::${trackId}`
  const libraryTracks = new Map(); // key: `${userId}::${trackId}`
  const r2 = new Map(); // key: r2Key -> { bytes: Uint8Array, httpMetadata, customMetadata, httpEtag }
  let putCalls = 0;
  let deleteCalls = 0;
  let authRateLimitWrites = 0;

  const db = {
    async batch(stmts) {
      const results = [];
      for (const s of stmts) results.push(await s.run());
      return results;
    },
    prepare(sql) {
      const norm = sql.replace(/\s+/g, " ").trim();
      const mk = (args = []) => ({
        bind(...nextArgs) {
          return mk(nextArgs);
        },
        async first() {
          if (norm.startsWith("SELECT user_id FROM devices WHERE id = ?")) {
            const d = devices.get(args[0]);
            return d ? { user_id: d.user_id } : null;
          }
          if (norm.startsWith("SELECT last_seen_at FROM devices WHERE id = ? AND user_id = ?")) {
            const d = devices.get(args[0]);
            return d && d.user_id === args[1] ? { last_seen_at: d.last_seen_at } : null;
          }
          if (norm.startsWith("SELECT id, email, display_name, password_hash, created_at FROM users WHERE email = ?")) {
            for (const u of users.values()) {
              if (u.email === args[0]) return u;
            }
            return null;
          }
          if (norm.startsWith("SELECT email FROM users WHERE id = ?")) {
            const u = users.get(args[0]);
            return u ? { email: u.email } : null;
          }
          if (norm.startsWith("SELECT id, email, display_name, created_at FROM users WHERE id = ?")) {
            const u = users.get(args[0]);
            return u ? { id: u.id, email: u.email, display_name: u.display_name, created_at: u.created_at } : null;
          }
          if (norm.startsWith("SELECT COALESCE(SUM(file_size_bytes), 0) AS used_bytes FROM (SELECT DISTINCT r2_key, file_size_bytes FROM cloud_tracks WHERE user_id = ? AND deleted_at IS NULL)")) {
            const seen = new Map();
            for (const row of cloudTracks.values()) {
              if (row.user_id === args[0] && row.deleted_at === null) seen.set(row.r2_key, row.file_size_bytes);
            }
            let sum = 0;
            for (const v of seen.values()) sum += v;
            return { used_bytes: sum };
          }
          if (norm.startsWith("SELECT COALESCE(SUM(file_size_bytes), 0) AS used_bytes FROM (SELECT DISTINCT r2_key, file_size_bytes FROM cloud_tracks WHERE deleted_at IS NULL)")) {
            const seen = new Map();
            for (const row of cloudTracks.values()) {
              if (row.deleted_at === null) seen.set(row.r2_key, row.file_size_bytes);
            }
            let sum = 0;
            for (const v of seen.values()) sum += v;
            return { used_bytes: sum };
          }
          if (norm.startsWith("SELECT COALESCE(SUM(artwork_size_bytes), 0) AS used_bytes FROM (SELECT DISTINCT artwork_r2_key, artwork_size_bytes FROM cloud_tracks WHERE user_id = ? AND deleted_at IS NULL AND artwork_r2_key IS NOT NULL)")) {
            const seen = new Map();
            for (const row of cloudTracks.values()) {
              if (row.user_id === args[0] && row.deleted_at === null && row.artwork_r2_key) seen.set(row.artwork_r2_key, row.artwork_size_bytes || 0);
            }
            let sum = 0;
            for (const v of seen.values()) sum += v;
            return { used_bytes: sum };
          }
          if (norm.startsWith("SELECT COALESCE(SUM(artwork_size_bytes), 0) AS used_bytes FROM (SELECT DISTINCT artwork_r2_key, artwork_size_bytes FROM cloud_tracks WHERE deleted_at IS NULL AND artwork_r2_key IS NOT NULL)")) {
            const seen = new Map();
            for (const row of cloudTracks.values()) {
              if (row.deleted_at === null && row.artwork_r2_key) seen.set(row.artwork_r2_key, row.artwork_size_bytes || 0);
            }
            let sum = 0;
            for (const v of seen.values()) sum += v;
            return { used_bytes: sum };
          }
          if (norm.startsWith("SELECT COUNT(*) AS cnt FROM cloud_tracks WHERE user_id = ? AND deleted_at IS NULL")) {
            let cnt = 0;
            for (const row of cloudTracks.values()) {
              if (row.user_id === args[0] && row.deleted_at === null) cnt++;
            }
            return { cnt };
          }
          if (norm.startsWith("SELECT COUNT(*) AS cnt FROM cloud_tracks WHERE r2_key = ? AND deleted_at IS NULL")) {
            let cnt = 0;
            for (const row of cloudTracks.values()) {
              if (row.r2_key === args[0] && row.deleted_at === null) cnt++;
            }
            return { cnt };
          }
          if (norm.startsWith("SELECT COUNT(*) AS cnt FROM cloud_tracks WHERE artwork_r2_key = ? AND deleted_at IS NULL")) {
            let cnt = 0;
            for (const row of cloudTracks.values()) {
              if (row.artwork_r2_key === args[0] && row.deleted_at === null) cnt++;
            }
            return { cnt };
          }
          if (norm.startsWith("SELECT r2_key, artwork_r2_key FROM cloud_tracks WHERE user_id = ? AND track_id = ? AND deleted_at IS NULL")) {
            const row = cloudTracks.get(`${args[0]}::${args[1]}`);
            return row && row.deleted_at === null ? { r2_key: row.r2_key, artwork_r2_key: row.artwork_r2_key } : null;
          }
          if (norm.startsWith("SELECT r2_key, artwork_r2_key, artwork_size_bytes FROM cloud_tracks WHERE user_id = ? AND track_id = ?")) {
            const row = cloudTracks.get(`${args[0]}::${args[1]}`);
            return row
              ? {
                  r2_key: row.r2_key,
                  artwork_r2_key: row.artwork_r2_key,
                  artwork_size_bytes: row.artwork_size_bytes || 0,
                }
              : null;
          }
          if (norm.startsWith("SELECT r2_key, file_size_bytes, mime_type, artwork_r2_key, artwork_size_bytes FROM cloud_tracks WHERE user_id = ? AND sha256 = ? AND deleted_at IS NULL LIMIT 1")) {
            for (const row of cloudTracks.values()) {
              if (row.user_id === args[0] && row.sha256 === args[1] && row.deleted_at === null) {
                return {
                  r2_key: row.r2_key,
                  file_size_bytes: row.file_size_bytes,
                  mime_type: row.mime_type,
                  artwork_r2_key: row.artwork_r2_key,
                  artwork_size_bytes: row.artwork_size_bytes || 0,
                };
              }
            }
            return null;
          }
          if (norm.startsWith("SELECT sha256 FROM cloud_tracks WHERE user_id = ? AND track_id = ? AND deleted_at IS NULL")) {
            const row = cloudTracks.get(`${args[0]}::${args[1]}`);
            return row && row.deleted_at === null ? { sha256: row.sha256 } : null;
          }
          if (norm.startsWith("SELECT r2_key, file_size_bytes, mime_type FROM cloud_tracks WHERE user_id = ? AND track_id = ? AND deleted_at IS NULL")) {
            const row = cloudTracks.get(`${args[0]}::${args[1]}`);
            return row && row.deleted_at === null
              ? { r2_key: row.r2_key, file_size_bytes: row.file_size_bytes, mime_type: row.mime_type }
              : null;
          }
          if (norm.startsWith("SELECT artwork_r2_key FROM cloud_tracks WHERE user_id = ? AND track_id = ? AND deleted_at IS NULL")) {
            const row = cloudTracks.get(`${args[0]}::${args[1]}`);
            return row && row.deleted_at === null ? { artwork_r2_key: row.artwork_r2_key } : null;
          }
          return null;
        },
        async all() {
          if (norm.startsWith("SELECT id, platform, device_name, last_seen_at FROM devices WHERE user_id = ?")) {
            const list = [...devices.values()].filter((d) => d.user_id === args[0]);
            return { results: list };
          }
          if (norm.includes("FROM library_tracks WHERE user_id = ? AND (updated_at > ? OR (updated_at = ? AND track_id > ?))")) {
            const list = [...libraryTracks.values()]
              .filter(
                (r) =>
                  r.user_id === args[0] &&
                  (r.updated_at > args[1] || (r.updated_at === args[2] && r.track_id > args[3])),
              )
              .sort((a, b) => a.updated_at.localeCompare(b.updated_at) || a.track_id.localeCompare(b.track_id))
              .slice(0, 501);
            return { results: list };
          }
          if (norm.includes("FROM library_tracks WHERE user_id = ? AND updated_at > ?")) {
            const list = [...libraryTracks.values()]
              .filter((r) => r.user_id === args[0] && r.updated_at > args[1])
              .sort((a, b) => a.updated_at.localeCompare(b.updated_at) || a.track_id.localeCompare(b.track_id))
              .slice(0, 501);
            return { results: list };
          }
          if (norm.includes("FROM cloud_tracks WHERE user_id = ? AND updated_at > ?")) {
            const list = [...cloudTracks.values()].filter((r) => r.user_id === args[0] && r.updated_at > args[1]);
            return { results: list };
          }
          return { results: [] };
        },
        async run() {
          if (norm.startsWith("INSERT INTO users")) {
            users.set(args[0], {
              id: args[0],
              email: args[1],
              display_name: args[2],
              password_hash: args[3],
              created_at: args[4],
            });
            return { success: true };
          }
          if (norm.startsWith("INSERT INTO devices")) {
            devices.set(args[0], {
              id: args[0],
              user_id: args[1],
              platform: args[2],
              device_name: args[3],
              last_seen_at: args[4],
            });
            return { success: true };
          }
          if (norm.startsWith("DELETE FROM devices WHERE id = ? AND user_id = ?")) {
            const d = devices.get(args[0]);
            if (d && d.user_id === args[1]) devices.delete(args[0]);
            return { success: true };
          }
          if (norm.startsWith("INSERT INTO library_tracks")) {
            const key = `${args[0]}::${args[1]}`;
            const prev = libraryTracks.get(key);
            const incomingUpdatedAt = args[10];
            if (!prev || incomingUpdatedAt >= prev.updated_at) {
              libraryTracks.set(key, {
                user_id: args[0],
                track_id: args[1],
                source_type: args[2] || prev?.source_type || "online",
                title: args[3] && args[3] !== "Track" ? args[3] : (prev?.title || args[3]),
                artist: args[4] && args[4] !== "Unknown Artist" ? args[4] : (prev?.artist || args[4]),
                album: args[5] && args[5] !== "Album" ? args[5] : (prev?.album || args[5]),
                duration_ms: args[6] > 0 ? args[6] : (prev?.duration_ms || 0),
                artwork_url: args[7] ?? prev?.artwork_url ?? null,
                format: args[8] || prev?.format || "OPUS",
                added_at: prev?.added_at || args[9],
                updated_at: incomingUpdatedAt,
                deleted_at: args[11] ?? null,
              });
            }
            return { success: true };
          }
          if (norm.startsWith("INSERT INTO cloud_tracks")) {
            const key = `${args[0]}::${args[1]}`;
            const prev = cloudTracks.get(key);
            cloudTracks.set(key, {
              user_id: args[0],
              track_id: args[1],
              sha256: args[2],
              r2_key: args[3],
              artwork_r2_key: args[4] ?? prev?.artwork_r2_key ?? null,
              artwork_size_bytes: args[5] > 0 ? args[5] : (prev?.artwork_size_bytes || 0),
              file_size_bytes: args[6],
              mime_type: args[7],
              title: args[8],
              artist: args[9],
              album: args[10],
              duration_ms: args[11],
              format: args[12],
              sample_rate: args[13],
              bit_depth: args[14],
              bitrate_kbps: args[15],
              updated_at: args[16],
              deleted_at: null,
            });
            return { success: true };
          }
          if (norm.startsWith("UPDATE cloud_tracks SET artwork_r2_key = ?, artwork_size_bytes = ?, updated_at = ? WHERE user_id = ? AND (track_id = ? OR artwork_r2_key = ?)")) {
            for (const row of cloudTracks.values()) {
              if (
                row.user_id === args[3] &&
                (row.track_id === args[4] || row.artwork_r2_key === args[5])
              ) {
                row.artwork_r2_key = args[0];
                row.artwork_size_bytes = args[1];
                row.updated_at = args[2];
              }
            }
            return { success: true };
          }
          if (norm.includes("auth_rate_limits") && (norm.startsWith("INSERT") || norm.startsWith("UPDATE") || norm.startsWith("DELETE"))) {
            authRateLimitWrites++;
            return { success: true };
          }
          if (norm.startsWith("UPDATE cloud_tracks SET deleted_at = ?, updated_at = ? WHERE user_id = ? AND track_id = ?")) {
            const row = cloudTracks.get(`${args[2]}::${args[3]}`);
            if (row) {
              row.deleted_at = args[0];
              row.updated_at = args[1];
            }
            return { success: true };
          }
          return { success: true };
        },
      });
      return mk();
    },
  };

  const MUSIC_BUCKET = {
    async put(key, body, opts = {}) {
      putCalls++;
      const buf = body instanceof Uint8Array
        ? body
        : new Uint8Array(await new Response(body).arrayBuffer());
      const actualSha = sha256Hex(buf);
      if (opts.sha256 && opts.sha256.toLowerCase() !== actualSha) {
        throw new Error("checksum mismatch");
      }
      r2.set(key, {
        bytes: buf,
        size: buf.byteLength,
        httpMetadata: opts.httpMetadata || {},
        customMetadata: opts.customMetadata || {},
        httpEtag: `"${actualSha.slice(0, 16)}"`,
      });
      return { key, size: buf.byteLength, httpEtag: `"${actualSha.slice(0, 16)}"` };
    },
    async head(key) {
      const obj = r2.get(key);
      if (!obj) return null;
      return { size: obj.size, httpMetadata: obj.httpMetadata, httpEtag: obj.httpEtag };
    },
    async get(key, opts = {}) {
      const obj = r2.get(key);
      if (!obj) return null;
      let slice = obj.bytes;
      if (opts.range) {
        const start = opts.range.offset || 0;
        const end = opts.range.length != null ? start + opts.range.length : obj.bytes.byteLength;
        slice = obj.bytes.subarray(start, end);
      }
      return {
        body: new Uint8Array(slice),
        size: obj.size,
        httpMetadata: obj.httpMetadata,
        httpEtag: obj.httpEtag,
      };
    },
    async delete(key) {
      deleteCalls++;
      r2.delete(key);
    },
  };

  return {
    env: { DB: db, MUSIC_BUCKET, JWT_SECRET: SECRET },
    cloudTracks,
    libraryTracks,
    r2,
    stats: () => ({ putCalls, deleteCalls, r2Count: r2.size, authRateLimitWrites }),
  };
}

async function req(env, method, path, { token, headers = {}, body } = {}) {
  const h = new Headers(headers);
  if (token) h.set("Authorization", `Bearer ${token}`);
  const init = { method, headers: h };
  if (body !== undefined) init.body = body;
  return worker.fetch(new Request(`https://sona.test${path}`, init), env);
}

test("GET /health reports 0.6.3 without touching DB or R2", async () => {
  const resp = await worker.fetch(new Request("https://sona.test/health"), {});
  assert.equal(resp.status, 200);
  const data = await resp.json();
  assert.equal(data.version, "0.6.3");
  assert.equal(data.status, "ok");
});

test("full R2 upload, SHA-256 dedup, Range 206/416, HEAD, artwork, delta sync & ref-counted delete", async () => {
  const mock = createMockEnv();

  // Register user on device A
  const regRes = await req(mock.env, "POST", "/api/v1/auth/register", {
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      email: "a@sona.dev",
      password: "password123",
      platform: "Linux",
      device_id: "dev-a",
    }),
  });
  assert.equal(regRes.status, 201);
  const { token, user } = await regRes.json();

  // Prepare 4096-byte deterministic audio buffer
  const audioBuf = new Uint8Array(4096);
  for (let i = 0; i < audioBuf.length; i++) audioBuf[i] = i % 251;
  const hash = sha256Hex(audioBuf);

  // Upload track 1
  const up1 = await req(mock.env, "PUT", "/api/v1/cloud/tracks/local_1", {
    token,
    headers: {
      "Content-Type": "audio/flac",
      "Content-Length": String(audioBuf.length),
      "X-Sona-Sha256": hash,
      "X-Sona-Meta": encodeMeta({
        title: "Studio One",
        artist: "Akira",
        album: "Master",
        duration_ms: 215000,
        format: "FLAC",
        sample_rate: 48000,
        bit_depth: 24,
      }),
    },
    body: audioBuf,
  });
  assert.equal(up1.status, 200);
  const up1Json = await up1.json();
  assert.equal(up1Json.deduplicated, false);
  assert.equal(up1Json.quota.used_bytes, 4096);
  assert.equal(up1Json.quota.limit_bytes, QUOTA_LIMIT);
  assert.equal(up1Json.quota.track_count, 1);
  assert.equal(mock.stats().putCalls, 1);

  // Upload same content as track 2 -> deduplicated! Zero extra R2 puts, same used_bytes
  const up2 = await req(mock.env, "PUT", "/api/v1/cloud/tracks/local_2", {
    token,
    headers: {
      "Content-Type": "audio/flac",
      "Content-Length": String(audioBuf.length),
      "X-Sona-Sha256": hash,
      "X-Sona-Meta": encodeMeta({ title: "Studio One Copy", artist: "Akira", format: "FLAC" }),
    },
    body: audioBuf,
  });
  assert.equal(up2.status, 200);
  const up2Json = await up2.json();
  assert.equal(up2Json.deduplicated, true);
  assert.equal(up2Json.r2_key, up1Json.r2_key);
  assert.equal(up2Json.quota.used_bytes, 4096);
  assert.equal(up2Json.quota.track_count, 2);
  assert.equal(mock.stats().putCalls, 1);

  // Upload artwork for track 1
  const artBytes = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3]);
  const artPut = await req(mock.env, "PUT", "/api/v1/cloud/artwork/local_1", {
    token,
    headers: { "Content-Type": "image/jpeg", "Content-Length": String(artBytes.length) },
    body: artBytes,
  });
  assert.equal(artPut.status, 200);

  const artGet = await req(mock.env, "GET", "/api/v1/cloud/artwork/local_1", { token });
  assert.equal(artGet.status, 200);
  assert.deepEqual(new Uint8Array(await artGet.arrayBuffer()), artBytes);

  // HEAD stream
  const headRes = await req(mock.env, "HEAD", "/api/v1/cloud/tracks/local_1/stream", { token });
  assert.equal(headRes.status, 200);
  assert.equal(headRes.headers.get("accept-ranges"), "bytes");
  assert.equal(headRes.headers.get("content-length"), "4096");

  // Range 206 partial (bytes=100-199)
  const r206 = await req(mock.env, "GET", "/api/v1/cloud/tracks/local_1/stream", {
    token,
    headers: { Range: "bytes=100-199" },
  });
  assert.equal(r206.status, 206);
  assert.equal(r206.headers.get("content-range"), "bytes 100-199/4096");
  assert.equal(r206.headers.get("content-length"), "100");
  assert.deepEqual(new Uint8Array(await r206.arrayBuffer()), audioBuf.subarray(100, 200));

  // Range suffix (bytes=-16)
  const rSuffix = await req(mock.env, "GET", "/api/v1/cloud/tracks/local_1/stream", {
    token,
    headers: { Range: "bytes=-16" },
  });
  assert.equal(rSuffix.status, 206);
  assert.equal(rSuffix.headers.get("content-range"), "bytes 4080-4095/4096");
  assert.deepEqual(new Uint8Array(await rSuffix.arrayBuffer()), audioBuf.subarray(4080, 4096));

  // Range open-ended (bytes=4090-)
  const rOpen = await req(mock.env, "GET", "/api/v1/cloud/tracks/local_1/stream", {
    token,
    headers: { Range: "bytes=4090-" },
  });
  assert.equal(rOpen.status, 206);
  assert.equal(rOpen.headers.get("content-range"), "bytes 4090-4095/4096");
  assert.equal((await rOpen.arrayBuffer()).byteLength, 6);

  // Range unsatisfiable -> 416
  const r416 = await req(mock.env, "GET", "/api/v1/cloud/tracks/local_1/stream", {
    token,
    headers: { Range: "bytes=5000-6000" },
  });
  assert.equal(r416.status, 416);
  assert.equal(r416.headers.get("content-range"), "bytes */4096");

  // Query token auth works for streaming
  const qRes = await req(mock.env, "GET", `/api/v1/cloud/tracks/local_1/stream?t=${encodeURIComponent(token)}`);
  assert.equal(qRes.status, 200);
  assert.equal((await qRes.arrayBuffer()).byteLength, 4096);

  // Delta sync includes cloud_tracks
  const delta1 = await req(mock.env, "POST", "/api/v1/sync/delta", {
    token,
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ since: null, device_id: "dev-a" }),
  });
  assert.equal(delta1.status, 200);
  const deltaJson = await delta1.json();
  assert.equal(deltaJson.cloud_tracks.length, 2);

  // Delete track 1 -> R2 object stays because track 2 still references it
  const del1 = await req(mock.env, "DELETE", "/api/v1/cloud/tracks/local_1", { token });
  assert.equal(del1.status, 200);
  assert.equal(mock.stats().r2Count, 1); // artwork deleted, audio kept!

  const stillThere = await req(mock.env, "GET", "/api/v1/cloud/tracks/local_2/stream", { token });
  assert.equal(stillThere.status, 200);

  // Delete track 2 -> last ref removed, R2 audio deleted, quota -> 0
  const del2 = await req(mock.env, "DELETE", "/api/v1/cloud/tracks/local_2", { token });
  assert.equal(del2.status, 200);
  const del2Json = await del2.json();
  assert.equal(del2Json.quota.used_bytes, 0);
  assert.equal(del2Json.quota.track_count, 0);
  assert.equal(mock.stats().r2Count, 0);

  // Revoke device -> subsequent cloud request returns 401
  const revokeRes = await req(mock.env, "DELETE", "/api/v1/devices/dev-a", { token });
  assert.equal(revokeRes.status, 200);
  const afterRevoke = await req(mock.env, "GET", "/api/v1/cloud/quota", { token });
  assert.equal(afterRevoke.status, 401);
  assert.ok(user.id);
});

test("enforces 100 MiB file limit (413), 5.5 GB quota including artwork (507), read-only auth/me, and sync batch cap (413)", async () => {
  const mock = createMockEnv();
  const regRes = await req(mock.env, "POST", "/api/v1/auth/register", {
    headers: { "Content-Type": "application/json", "CF-Connecting-IP": "10.9.9.1" },
    body: JSON.stringify({ email: "q@sona.dev", password: "password123", device_id: "dev-q" }),
  });
  const { token, user } = await regRes.json();

  // GET /api/v1/auth/me must NOT write to auth_rate_limits in D1
  const rlWritesBefore = mock.stats().authRateLimitWrites;
  const meRes = await req(mock.env, "GET", "/api/v1/auth/me", {
    token,
    headers: { "CF-Connecting-IP": "10.9.9.1" },
  });
  assert.equal(meRes.status, 200);
  assert.equal(mock.stats().authRateLimitWrites, rlWritesBefore);

  // Over 100 MiB -> 413
  const big = await req(mock.env, "PUT", "/api/v1/cloud/tracks/local_big", {
    token,
    headers: {
      "Content-Type": "audio/flac",
      "Content-Length": String(MAX_FILE + 1),
      "X-Sona-Sha256": "a".repeat(64),
      "CF-Connecting-IP": "10.9.9.2",
    },
    body: new Uint8Array([1, 2, 3]),
  });
  assert.equal(big.status, 413);

  // Oversized delta sync batch -> 413
  const hugeBatch = await req(mock.env, "POST", "/api/v1/sync/delta", {
    token,
    headers: { "Content-Type": "application/json", "CF-Connecting-IP": "10.9.9.2" },
    body: JSON.stringify({
      favorites: Array.from({ length: 501 }, (_, i) => ({ track_id: `t_${i}` })),
    }),
  });
  assert.equal(hugeBatch.status, 413);

  // Seed DB near 5.5 GB quota (leaving only 10 bytes)
  mock.cloudTracks.set(`${user.id}::existing`, {
    user_id: user.id,
    track_id: "existing",
    sha256: "b".repeat(64),
    r2_key: `users/${user.id}/audio/${"b".repeat(64)}.flac`,
    artwork_r2_key: `users/${user.id}/art/${"b".repeat(64)}.jpg`,
    artwork_size_bytes: 100_000,
    file_size_bytes: QUOTA_LIMIT - 100_010,
    mime_type: "audio/flac",
    title: "Huge",
    artist: "Artist",
    album: "Album",
    duration_ms: 1000,
    format: "FLAC",
    updated_at: new Date().toISOString(),
    deleted_at: null,
  });

  const overflow = new Uint8Array(64);
  const res507 = await req(mock.env, "PUT", "/api/v1/cloud/tracks/local_over", {
    token,
    headers: {
      "Content-Type": "audio/flac",
      "Content-Length": String(overflow.length),
      "X-Sona-Sha256": sha256Hex(overflow),
      "CF-Connecting-IP": "10.9.9.3",
    },
    body: overflow,
  });
  assert.equal(res507.status, 507);
  const body507 = await res507.json();
  assert.match(body507.error, /5\.5 ГБ/);

  // Artwork upload exceeding remaining 10 bytes -> 507
  const artOverflow = new Uint8Array(64);
  const art507 = await req(mock.env, "PUT", "/api/v1/cloud/artwork/existing", {
    token,
    headers: {
      "Content-Type": "image/jpeg",
      "Content-Length": String(artOverflow.length),
      "CF-Connecting-IP": "10.9.9.4",
    },
    body: artOverflow,
  });
  assert.equal(art507.status, 507);
});

test("library_tracks delta sync: LWW, tombstones, 200 batch limit, benchmark exclusion & artist duration sanitize", async () => {
  const mock = createMockEnv();
  const regRes = await req(mock.env, "POST", "/api/v1/auth/register", {
    headers: { "Content-Type": "application/json", "CF-Connecting-IP": "10.8.0.1" },
    body: JSON.stringify({ email: "lib@sona.dev", password: "password123", device_id: "dev-lib-a" }),
  });
  const { token } = await regRes.json();

  // > 200 library_tracks -> 413
  const tooMany = await req(mock.env, "POST", "/api/v1/sync/delta", {
    token,
    headers: { "Content-Type": "application/json", "CF-Connecting-IP": "10.8.0.2" },
    body: JSON.stringify({
      library_tracks: Array.from({ length: 201 }, (_, i) => ({ track_id: `yt_${i}` })),
    }),
  });
  assert.equal(tooMany.status, 413);

  const t1 = "2026-12-29T10:00:00.000Z";
  const t2 = "2026-12-29T10:05:00.000Z";
  const pushRes = await req(mock.env, "POST", "/api/v1/sync/delta", {
    token,
    headers: { "Content-Type": "application/json", "CF-Connecting-IP": "10.8.0.3" },
    body: JSON.stringify({
      library_tracks: [
        {
          track_id: "yt_abc123",
          source_type: "online",
          title: "High Enough",
          artist: "3:52",
          album: "Every Where Is Some Where",
          duration_ms: 232000,
          artwork_url: "https://i.ytimg.com/vi/abc123/hq.jpg",
          format: "OPUS",
          added_at: t1,
          updated_at: t1,
        },
        {
          track_id: "local_deadbeef",
          source_type: "local",
          title: "My Demo",
          artist: "Indie Artist",
          album: "Demos",
          duration_ms: 180000,
          artwork_url: "/home/user/Music/cover.jpg",
          format: "FLAC",
          added_at: t1,
          updated_at: t1,
        },
        {
          track_id: "bench_001",
          source_type: "local",
          title: "Bench Track 1",
          artist: "Sona Audio Lab",
          album: "Benchmark Suite",
          duration_ms: 1000,
          format: "FLAC",
          added_at: t1,
          updated_at: t1,
        },
      ],
    }),
  });
  assert.equal(pushRes.status, 200);
  const pulled = await pushRes.json();
  assert.equal(pulled.library_tracks.length, 2);
  const online = pulled.library_tracks.find((t) => t.track_id === "yt_abc123");
  const local = pulled.library_tracks.find((t) => t.track_id === "local_deadbeef");
  assert.equal(online.artist, "");
  assert.equal(online.artwork_url, "https://i.ytimg.com/vi/abc123/hq.jpg");
  assert.equal(local.artwork_url, null);

  // Older LWW update is ignored; tombstone at t2 wins
  const delRes = await req(mock.env, "POST", "/api/v1/sync/delta", {
    token,
    headers: { "Content-Type": "application/json", "CF-Connecting-IP": "10.8.0.4" },
    body: JSON.stringify({
      library_tracks: [
        {
          track_id: "yt_abc123",
          title: "Stale Title",
          artist: "K.Flay",
          updated_at: "2026-12-29T09:59:00.000Z",
        },
        {
          track_id: "local_deadbeef",
          title: "My Demo",
          artist: "Indie Artist",
          updated_at: t2,
          deleted_at: t2,
        },
      ],
    }),
  });
  assert.equal(delRes.status, 200);
  const afterDel = await delRes.json();
  assert.equal(afterDel.library_tracks.find((t) => t.track_id === "yt_abc123").title, "High Enough");
  assert.equal(afterDel.library_tracks.find((t) => t.track_id === "local_deadbeef").deleted_at, t2);
});

test("Stage 1: D1 migration 0004+0005 has no duplicate artwork_size_bytes, dedup preserves artwork quota, invalid encoding returns 400", async () => {
  const { readFileSync } = await import("node:fs");
  const { createHash } = await import("node:crypto");
  const m0004 = readFileSync(new URL("../migrations/0004_cloud_tracks.sql", import.meta.url), "utf8");
  const m0005 = readFileSync(new URL("../migrations/0005_artwork_size_bytes.sql", import.meta.url), "utf8");
  assert.equal(m0004.includes("artwork_size_bytes"), false, "0004 must not duplicate artwork_size_bytes");
  assert.equal(m0005.includes("ADD COLUMN artwork_size_bytes"), true);

  const mock = createMockEnv();
  const regRes = await req(mock.env, "POST", "/api/v1/auth/register", {
    headers: { "Content-Type": "application/json", "CF-Connecting-IP": "10.9.0.1" },
    body: JSON.stringify({
      email: "dedup@example.com",
      display_name: "Dedup",
      password: "Password123!",
      device_id: "dev_dedup",
      platform: "Linux",
      device_name: "Dedup Box",
    }),
  });
  const { token } = await regRes.json();

  const audio = new Uint8Array(1024).fill(7);
  const sha = createHash("sha256").update(audio).digest("hex");
  const art = new Uint8Array(256).fill(9);

  // Upload original track + artwork
  assert.equal(
    (
      await req(mock.env, "PUT", "/api/v1/cloud/tracks/orig_1", {
        token,
        headers: {
          "Content-Type": "audio/flac",
          "Content-Length": String(audio.byteLength),
          "X-Sona-Sha256": sha,
          "X-Sona-Meta": encodeURIComponent(JSON.stringify({ title: "Orig", artist: "A", format: "FLAC" })),
          "CF-Connecting-IP": "10.9.0.2",
        },
        body: audio,
      })
    ).status,
    200,
  );
  assert.equal(
    (
      await req(mock.env, "PUT", "/api/v1/cloud/artwork/orig_1", {
        token,
        headers: {
          "Content-Type": "image/jpeg",
          "Content-Length": String(art.byteLength),
          "CF-Connecting-IP": "10.9.0.2",
        },
        body: art,
      })
    ).status,
    200,
  );

  // Upload deduped copy inheriting artwork_size_bytes
  const dupRes = await req(mock.env, "PUT", "/api/v1/cloud/tracks/dup_2", {
    token,
    headers: {
      "Content-Type": "audio/flac",
      "Content-Length": String(audio.byteLength),
      "X-Sona-Sha256": sha,
      "X-Sona-Meta": encodeURIComponent(JSON.stringify({ title: "Dup", artist: "A", format: "FLAC" })),
      "CF-Connecting-IP": "10.9.0.2",
    },
    body: audio,
  });
  assert.equal(dupRes.status, 200);
  const dupBody = await dupRes.json();
  assert.equal(dupBody.deduplicated, true);

  // Delete original track; quota must still include artwork_size_bytes via dup_2
  assert.equal(
    (
      await req(mock.env, "DELETE", "/api/v1/cloud/tracks/orig_1", {
        token,
        headers: { "CF-Connecting-IP": "10.9.0.2" },
      })
    ).status,
    200,
  );
  const qRes = await req(mock.env, "GET", "/api/v1/cloud/quota", {
    token,
    headers: { "CF-Connecting-IP": "10.9.0.2" },
  });
  const q = await qRes.json();
  assert.equal(q.used_bytes, audio.byteLength + art.byteLength);

  // Malformed URL encoding must return 400, not 500
  const badTrack = await req(mock.env, "GET", "/api/v1/cloud/tracks/%E0%A4%A/stream", {
    token,
    headers: { "CF-Connecting-IP": "10.9.0.3" },
  });
  assert.equal(badTrack.status, 400);

  const badDev = await req(mock.env, "DELETE", "/api/v1/devices/%E0%A4%A", {
    token,
    headers: { "CF-Connecting-IP": "10.9.0.3" },
  });
  assert.equal(badDev.status, 400);
});

test("Stage 3: /auth/me and DELETE /devices/:id reject tokens without did and revoked devices", async () => {
  const mock = createMockEnv();
  const regRes = await req(mock.env, "POST", "/api/v1/auth/register", {
    headers: { "Content-Type": "application/json", "CF-Connecting-IP": "10.10.0.1" },
    body: JSON.stringify({
      email: "sec@example.com",
      display_name: "Sec",
      password: "Password123!",
      device_id: "dev_sec_1",
      platform: "Linux",
      device_name: "Sec Box",
    }),
  });
  const { token, user } = await regRes.json();

  // Revoke device -> /auth/me and DELETE /devices must return 401
  assert.equal((await req(mock.env, "DELETE", "/api/v1/devices/dev_sec_1", { token })).status, 200);
  assert.equal((await req(mock.env, "GET", "/api/v1/auth/me", { token })).status, 401);
  assert.equal((await req(mock.env, "DELETE", "/api/v1/devices/dev_sec_1", { token })).status, 401);

  // Forge JWT signed with valid secret but missing `did`
  const b64u = (str) => Buffer.from(str).toString("base64url");
  const { createHmac } = await import("node:crypto");
  const hdr = b64u(JSON.stringify({ alg: "HS256", typ: "JWT" }));
  const pay = b64u(JSON.stringify({ sub: user.id, email: user.email, exp: Math.floor(Date.now() / 1000) + 3600 }));
  const sig = createHmac("sha256", mock.env.JWT_SECRET).update(`${hdr}.${pay}`).digest("base64url");
  const noDidToken = `${hdr}.${pay}.${sig}`;
  assert.equal((await req(mock.env, "GET", "/api/v1/auth/me", { token: noDidToken })).status, 401);
});

test("Stage 5: stream-token scoping (cloud_read rejected on /auth/me & /sync/delta) and cursor pagination >500", async () => {
  const { createHash } = await import("node:crypto");
  const mock = createMockEnv();
  const regRes = await req(mock.env, "POST", "/api/v1/auth/register", {
    headers: { "Content-Type": "application/json", "CF-Connecting-IP": "10.11.0.1" },
    body: JSON.stringify({
      email: "v2@example.com",
      display_name: "V2",
      password: "Password123!",
      device_id: "dev_v2",
      platform: "Linux",
      device_name: "V2 Box",
    }),
  });
  const { token } = await regRes.json();

  // Issue short-lived scoped stream token
  const stRes = await req(mock.env, "POST", "/api/v1/cloud/stream-token", {
    token,
    headers: { "Content-Type": "application/json", "CF-Connecting-IP": "10.11.0.2" },
    body: JSON.stringify({ track_id: "st_track_1" }),
  });
  assert.equal(stRes.status, 200);
  const { token: streamTok, expires_at } = await stRes.json();
  assert.ok(streamTok);
  assert.ok(expires_at);

  // Scoped stream token MUST be rejected on non-stream endpoints
  assert.equal((await req(mock.env, "GET", "/api/v1/auth/me", { token: streamTok })).status, 403);
  assert.equal(
    (
      await req(mock.env, "POST", "/api/v1/sync/delta", {
        token: streamTok,
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({}),
      })
    ).status,
    403,
  );

  // Upload track and verify stream token works via ?t=
  const audio = new Uint8Array(512).fill(5);
  const sha = createHash("sha256").update(audio).digest("hex");
  assert.equal(
    (
      await req(mock.env, "PUT", "/api/v1/cloud/tracks/st_track_1", {
        token,
        headers: {
          "Content-Type": "audio/opus",
          "Content-Length": String(audio.byteLength),
          "X-Sona-Sha256": sha,
          "X-Sona-Meta": encodeURIComponent(JSON.stringify({ title: "ST", artist: "A", format: "OPUS" })),
        },
        body: audio,
      })
    ).status,
    200,
  );
  assert.equal(
    (await req(mock.env, "GET", `/api/v1/cloud/tracks/st_track_1/stream?t=${encodeURIComponent(streamTok)}`)).status,
    200,
  );

  // Seed 520 library tracks in 3 batches (200 + 200 + 120)
  for (let b = 0; b < 3; b++) {
    const start = b * 200;
    const end = Math.min(start + 200, 520);
    const batch = [];
    for (let i = start; i < end; i++) {
      const ts = new Date(Date.parse("2026-12-01T00:00:00.000Z") + i * 1000).toISOString();
      batch.push({
        track_id: `lt_${String(i).padStart(4, "0")}`,
        source_type: "online",
        title: `Song ${i}`,
        artist: `Artist ${i}`,
        updated_at: ts,
      });
    }
    const pr = await req(mock.env, "POST", "/api/v1/sync/delta", {
      token,
      headers: { "Content-Type": "application/json", "CF-Connecting-IP": "10.11.0.3" },
      body: JSON.stringify({ library_tracks: batch }),
    });
    assert.equal(pr.status, 200);
  }

  // Pull page 1 -> 500 tracks + has_more: true + next_cursor
  const p1 = await (
    await req(mock.env, "POST", "/api/v1/sync/delta", {
      token,
      headers: { "Content-Type": "application/json", "CF-Connecting-IP": "10.11.0.4" },
      body: JSON.stringify({ since: null }),
    })
  ).json();
  assert.equal(p1.library_tracks.length, 500);
  assert.equal(p1.has_more, true);
  assert.ok(p1.next_cursor?.track_id);

  // Pull page 2 -> remaining 20 tracks + has_more: false
  const p2 = await (
    await req(mock.env, "POST", "/api/v1/sync/delta", {
      token,
      headers: { "Content-Type": "application/json", "CF-Connecting-IP": "10.11.0.4" },
      body: JSON.stringify({ since: null, library_tracks_cursor: p1.next_cursor }),
    })
  ).json();
  assert.equal(p2.library_tracks.length, 20);
  assert.equal(p2.has_more, false);
});
