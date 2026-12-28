# Sona

Minimalist, studio-grade cross-platform music player for **Windows**, **Linux (Debian/AppImage)**, **Android**, and **iOS (iPhone)**.

Built for speed, low RAM/CPU usage, offline-first listening, local FLAC/MP3/Opus libraries, online streaming, and seamless account sync across all your devices.

---

## Downloads

Get the latest installers from [GitHub Releases](https://github.com/Akira-vs96/sona/releases/latest):

| Platform | Package | Download |
| :--- | :--- | :--- |
| **Windows (x64)** | Installer (`.exe`) | [Sona-Setup-x64.exe](https://github.com/Akira-vs96/sona/releases/latest) |
| **Windows (x64)** | Portable (`.zip`) | [Sona-Windows-x64-portable.zip](https://github.com/Akira-vs96/sona/releases/latest) |
| **Linux (Debian/Ubuntu)** | Package (`.deb`) | [sona_amd64.deb](https://github.com/Akira-vs96/sona/releases/latest) |
| **Linux (Universal)** | AppImage (`.AppImage`) | [Sona-x86_64.AppImage](https://github.com/Akira-vs96/sona/releases/latest) |
| **Android** | ARM64 (`.apk`) | [sona-arm64-v8a-release.apk](https://github.com/Akira-vs96/sona/releases/latest) |
| **Android** | Universal (`.apk`) | [sona-universal-release.apk](https://github.com/Akira-vs96/sona/releases/latest) |
| **iOS (iPhone)** | Unsigned IPA (`.ipa`) | [Sona-iOS-unsigned.ipa](https://github.com/Akira-vs96/sona/releases/latest) |

### Installing `.ipa` on iPhone (AltStore / SideStore / Sideloadly)
1. Download `Sona-iOS-unsigned.ipa` from the latest GitHub Release.
2. Open **AltStore**, **SideStore**, or **Sideloadly** on your computer/device.
3. Select `Sona-iOS-unsigned.ipa`, sign it with your free Apple ID, and install it on your iPhone.
4. On iOS, go to **Settings → General → VPN & Device Management** and trust your developer profile.

> Optional: Fork maintainers can add Apple certificate secrets (`IOS_P12_BASE64`, `IOS_P12_PASSWORD`, `IOS_PROVISION_BASE64`) in GitHub repository secrets to produce signed TestFlight/App Store builds automatically.

---

## Design Philosophy

Strict minimalist studio aesthetic — no neon glows, no gradients, no blurred glassmorphism:
- **Graphite dark palette (default):** `#0F0F12` background, `#141418` shell, `#1A1A20` surfaces with crisp `1px solid #25252B` borders.
- **Single accent:** coral-red `#F25444` (plus functional `#2EC27E` strictly for Offline / Synced status indicators).
- **Light & System themes** included in the same clean aesthetic.
- **Typography:** `Inter` / system sans-serif.

---

## Features & Architecture

- **Audio Engine (`media_kit` / `libmpv`, strict audio-only):**
  - `vid=no`, `vo=null`, capped demuxer buffers (`16 MiB` forward / `8 MiB` back).
  - Supports FLAC, Opus, MP3, AAC, OGG, WAV.
  - Gapless playback, configurable crossfade (`0–12s`), ReplayGain, 10-band EQ (desktop) / 5-band EQ (mobile) with Preamp (`-12..+12 dB`) and presets, Sleep Timer, audio output selection (`PipeWire` / `WASAPI`).
- **Rust Core (`rust_core/`):**
  - Native C-ABI library loaded inside Dart `Isolate.run` via `dart:ffi` (with pure-Dart fallback).
  - Fast directory scanning, ID3/FLAC/Vorbis/Opus metadata extraction (`lofty`), and normalized waveform peak generation.
- **Offline-First & Background Playback:**
  - Local SQLite (`drift`, `WAL` mode, indexed queries, background isolate).
  - **Linux:** MPRIS2 (D-Bus) + system tray (`ayatana-appindicator3`), minimize-to-tray on close.
  - **Windows:** System tray + SMTC (System Media Transport Controls).
  - **Android:** Foreground Service (`mediaPlayback`), `MediaSession`, Audio Focus, `AUDIO_BECOMING_NOISY`, partial `WakeLock` only during active playback.
  - **iOS:** `UIBackgroundModes: audio`, `AVAudioSession.playback`, `MPNowPlayingInfoCenter`.
  - Zero UI tickers, animations, or waveform redraws while paused or minimized/backgrounded.
- **Online Streaming (`MusicSource` abstraction):**
  - Hybrid `InnerTubeMusicSource` (YouTube Music InnerTube + Piped fallback) + `LocalMusicSource`.
  - Synced LRC lyrics via [LRCLIB](https://lrclib.net) with local SQLite cache.
  - One-click track/album downloads with cache limit management and auto-cache option.
- **Sync Server (Live Free Tier on Cloudflare Workers + D1, plus Rust self-host):**
  - Default live endpoint: `https://sona-sync.a-nurasyl-78.workers.dev` (zero cold starts, Cloudflare D1 SQLite, pure Web Crypto PBKDF2 + HMAC-SHA256 JWT).
  - Self-hosting option in `server/`: lightweight Rust (`Axum` + `SQLx`) delta-sync API designed for free-tier **Render** + **Neon PostgreSQL**.
  - Zero-DB `GET /health` endpoint on both backends.
  - Bidirectional `updated_at` delta-sync with tombstones for favorites, playlists, play history, playback state, and settings.

---

## Self-Hosting the Sync Server (Render + Neon Free Tier)

1. Create a free PostgreSQL database on [Neon](https://neon.tech) and copy the connection string (`DATABASE_URL`).
2. Deploy this repo to [Render](https://render.com) using the included `render.yaml` blueprint (free web service plan).
3. Set environment variables on Render:
   - `DATABASE_URL` — Neon PostgreSQL URI
   - `JWT_SECRET` — random 32+ character secret
4. Configure the server URL in **Sona → Settings → Account & Sync**.

---

## Development

```bash
# Run Rust core tests
cd rust_core && cargo test

# Run sync server tests
cd server && cargo test

# Run Flutter analyzer & tests
flutter analyze
flutter test

# Run on Linux
flutter run -d linux
```

## License

[MIT](LICENSE)
