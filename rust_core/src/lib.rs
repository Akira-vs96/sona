use lofty::config::ParseOptions;
use lofty::file::{AudioFile, TaggedFileExt};
use lofty::probe::Probe;
use lofty::tag::Accessor;
use serde::{Deserialize, Serialize};
use std::collections::HashSet;
use std::ffi::{CStr, CString};
use std::fs::{self, File};
use std::io::{Read, Seek, SeekFrom};
use std::os::raw::c_char;
use std::path::{Path, PathBuf};
use symphonia::core::audio::SampleBuffer;
use symphonia::core::codecs::{DecoderOptions, CODEC_TYPE_NULL};
use symphonia::core::errors::Error as SymphoniaError;
use symphonia::core::formats::FormatOptions;
use symphonia::core::io::MediaSourceStream;
use symphonia::core::meta::MetadataOptions;
use symphonia::core::probe::Hint;
use walkdir::WalkDir;

const AUDIO_EXTENSIONS: &[&str] = &["flac", "mp3", "opus", "ogg", "m4a", "aac", "wav"];

#[derive(Debug, Clone, Serialize)]
pub struct ScannedTrack {
    pub local_path: String,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub track_number: Option<u32>,
    pub duration_ms: u64,
    pub format: String,
    pub sample_rate: Option<u32>,
    pub bit_depth: Option<u8>,
    pub bitrate_kbps: Option<u32>,
    pub file_size_bytes: u64,
    pub artwork_path: Option<String>,
}

fn is_audio_file(path: &Path) -> bool {
    path.extension()
        .and_then(|e| e.to_str())
        .map(|ext| AUDIO_EXTENSIONS.contains(&ext.to_ascii_lowercase().as_str()))
        .unwrap_or(false)
}

fn fallback_title(path: &Path) -> String {
    path.file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("Unknown Track")
        .to_string()
}

fn simple_hash(s: &str) -> u64 {
    let mut hash: u64 = 0xcbf29ce484222325;
    for b in s.as_bytes() {
        hash ^= *b as u64;
        hash = hash.wrapping_mul(0x100000001b3);
    }
    hash
}

fn read_single_file(path: &Path, cover_cache_dir: Option<&Path>) -> Option<ScannedTrack> {
    let metadata = fs::metadata(path).ok()?;
    let file_size_bytes = metadata.len();
    let ext = path
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or("audio")
        .to_ascii_uppercase();

    let parse_opts = ParseOptions::new().read_cover_art(cover_cache_dir.is_some());
    let tagged = Probe::open(path)
        .ok()
        .and_then(|p| p.options(parse_opts).read().ok());

    let (
        title,
        artist,
        album,
        track_number,
        duration_ms,
        sample_rate,
        bit_depth,
        bitrate_kbps,
        artwork_path,
    ) = if let Some(tf) = tagged {
        let props = tf.properties();
        let dur_ms = props.duration().as_millis() as u64;
        let sr = props.sample_rate();
        let bd = props.bit_depth();
        let br = props.audio_bitrate();

        let tag = tf.primary_tag().or_else(|| tf.first_tag());
        let (title, artist, album, tn, art_path) = if let Some(t) = tag {
            let art = cover_cache_dir.and_then(|cache_dir| {
                let pic = t.pictures().first()?;
                if fs::create_dir_all(cache_dir).is_err() {
                    return None;
                }
                let hash = simple_hash(&path.to_string_lossy());
                let out_path = cache_dir.join(format!("cover_{:016x}.jpg", hash));
                if !out_path.exists() {
                    let _ = fs::write(&out_path, pic.data());
                }
                Some(out_path.to_string_lossy().to_string())
            });

            (
                t.title()
                    .map(|s| s.to_string())
                    .filter(|s| !s.trim().is_empty())
                    .unwrap_or_else(|| fallback_title(path)),
                t.artist()
                    .map(|s| s.to_string())
                    .filter(|s| !s.trim().is_empty())
                    .unwrap_or_else(|| "Unknown Artist".to_string()),
                t.album()
                    .map(|s| s.to_string())
                    .filter(|s| !s.trim().is_empty())
                    .unwrap_or_else(|| "Unknown Album".to_string()),
                t.track(),
                art,
            )
        } else {
            (
                fallback_title(path),
                "Unknown Artist".to_string(),
                "Unknown Album".to_string(),
                None,
                None,
            )
        };

        (title, artist, album, tn, dur_ms, sr, bd, br, art_path)
    } else {
        (
            fallback_title(path),
            "Unknown Artist".to_string(),
            "Unknown Album".to_string(),
            None,
            0,
            None,
            None,
            None,
            None,
        )
    };

    Some(ScannedTrack {
        local_path: path.to_string_lossy().to_string(),
        title,
        artist,
        album,
        track_number,
        duration_ms,
        format: ext,
        sample_rate,
        bit_depth,
        bitrate_kbps,
        file_size_bytes,
        artwork_path,
    })
}

pub fn scan_directory_internal(dir_path: &str, cover_cache_dir: Option<&str>) -> Vec<ScannedTrack> {
    let root = Path::new(dir_path);
    if !root.exists() {
        return Vec::new();
    }
    let cache = cover_cache_dir
        .filter(|s| !s.is_empty())
        .map(Path::new);

    let mut paths: Vec<PathBuf> = Vec::new();
    for entry in WalkDir::new(root)
        .follow_links(false)
        .into_iter()
        .filter_map(|e| e.ok())
    {
        let p = entry.path();
        if p.is_file() && is_audio_file(p) {
            paths.push(p.to_path_buf());
        }
    }

    let mut results = if paths.len() >= 16 {
        let workers = std::thread::available_parallelism()
            .map(|n| n.get().clamp(2, 8))
            .unwrap_or(4)
            .min(paths.len());
        let chunk_size = paths.len().div_ceil(workers);
        std::thread::scope(|scope| {
            let handles: Vec<_> = paths
                .chunks(chunk_size)
                .map(|chunk| {
                    scope.spawn(move || {
                        let mut local = Vec::with_capacity(chunk.len());
                        for p in chunk {
                            if let Some(track) = read_single_file(p, cache) {
                                local.push(track);
                            }
                        }
                        local
                    })
                })
                .collect();
            let mut merged = Vec::with_capacity(paths.len());
            for h in handles {
                if let Ok(part) = h.join() {
                    merged.extend(part);
                }
            }
            merged
        })
    } else {
        let mut local = Vec::with_capacity(paths.len());
        for p in &paths {
            if let Some(track) = read_single_file(p, cache) {
                local.push(track);
            }
        }
        local
    };

    results.sort_by(|a, b| a.local_path.cmp(&b.local_path));
    results
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct ParsedLrcLine {
    pub timestamp_ms: u64,
    pub text: String,
}

/// Zero-regex LRC parser supporting `[mm:ss.xx]`, `[mm:ss.xxx]`, and multi-timestamp lines.
pub fn parse_lrc_internal(raw: &str) -> Vec<ParsedLrcLine> {
    let mut out = Vec::new();
    for raw_line in raw.lines() {
        let line = raw_line.trim();
        if line.is_empty() {
            continue;
        }
        let bytes = line.as_bytes();
        let mut i = 0;
        let mut timestamps = Vec::new();
        let mut stripped = String::with_capacity(line.len());

        while i < bytes.len() {
            if bytes[i] == b'[' {
                if let Some(rel_end) = line[i + 1..].find(']') {
                    let end = i + 1 + rel_end;
                    let inner = &line[i + 1..end];
                    if let Some(ms) = parse_lrc_timestamp(inner) {
                        timestamps.push(ms);
                        i = end + 1;
                        continue;
                    }
                }
            }
            let ch = line[i..].chars().next().unwrap();
            stripped.push(ch);
            i += ch.len_utf8();
        }

        if timestamps.is_empty() {
            continue;
        }
        let text = stripped.trim();
        if text.is_empty() {
            continue;
        }
        for ts in timestamps {
            out.push(ParsedLrcLine {
                timestamp_ms: ts,
                text: text.to_string(),
            });
        }
    }
    out.sort_by_key(|l| l.timestamp_ms);
    out
}

fn parse_lrc_timestamp(inner: &str) -> Option<u64> {
    let (mins_str, rest) = inner.split_once(':')?;
    if mins_str.is_empty() || mins_str.len() > 2 || !mins_str.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let (secs_str, frac_str) = match rest.split_once('.') {
        Some((s, f)) => (s, Some(f)),
        None => (rest, None),
    };
    if secs_str.len() != 2 || !secs_str.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let mins: u64 = mins_str.parse().ok()?;
    let secs: u64 = secs_str.parse().ok()?;
    let ms: u64 = match frac_str {
        None => 0,
        Some(f) => {
            if f.is_empty() || f.len() > 3 || !f.bytes().all(|b| b.is_ascii_digit()) {
                return None;
            }
            match f.len() {
                1 => f.parse::<u64>().ok()? * 100,
                2 => f.parse::<u64>().ok()? * 10,
                _ => f.parse::<u64>().ok()?,
            }
        }
    };
    Some(mins * 60_000 + secs * 1_000 + ms)
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct ParsedM3uEntry {
    pub path: String,
    pub artist: String,
    pub title: String,
    pub duration_ms: u64,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct ParsedM3u {
    pub title: Option<String>,
    pub entries: Vec<ParsedM3uEntry>,
}

fn split_artist_title(label: &str) -> (String, String) {
    let trimmed = label.trim();
    for sep in [" - ", " — ", " – "] {
        if let Some((a, t)) = trimmed.split_once(sep) {
            let artist = a.trim();
            let title = t.trim();
            if !artist.is_empty() && !title.is_empty() {
                return (artist.to_string(), title.to_string());
            }
        }
    }
    (String::new(), trimmed.to_string())
}

fn strip_bom(content: &str) -> &str {
    content.strip_prefix('\u{feff}').unwrap_or(content)
}

/// Zero-regex `.m3u` / `.m3u8` parser extracting `#PLAYLIST:`, `#EXTINF:`, and entries.
pub fn parse_m3u_internal(content: &str) -> ParsedM3u {
    let cleaned = strip_bom(content);
    let mut playlist_title: Option<String> = None;
    let mut pending_artist = String::new();
    let mut pending_title = String::new();
    let mut pending_duration_ms: u64 = 0;
    let mut entries = Vec::new();

    for raw in cleaned.lines() {
        let line = raw.trim();
        if line.is_empty() {
            continue;
        }
        if let Some(rest) = line.strip_prefix("#PLAYLIST:") {
            let t = rest.trim();
            if !t.is_empty() {
                playlist_title = Some(t.to_string());
            }
            continue;
        }
        if let Some(body) = line.strip_prefix("#EXTINF:") {
            let (dur_part, label_opt) = match body.split_once(',') {
                Some((d, l)) => (d.trim(), Some(l.trim())),
                None => (body.trim(), None),
            };
            let dur_token = dur_part.split_whitespace().next().unwrap_or("");
            if let Ok(sec) = dur_token.parse::<i64>() {
                pending_duration_ms = if sec > 0 { (sec as u64) * 1000 } else { 0 };
            } else {
                pending_duration_ms = 0;
            }
            if let Some(label) = label_opt {
                let (artist, title) = split_artist_title(label);
                pending_artist = artist;
                pending_title = title;
            }
            continue;
        }
        if line.starts_with('#') {
            continue;
        }
        entries.push(ParsedM3uEntry {
            path: line.to_string(),
            artist: std::mem::take(&mut pending_artist),
            title: std::mem::take(&mut pending_title),
            duration_ms: std::mem::take(&mut pending_duration_ms),
        });
    }

    ParsedM3u {
        title: playlist_title,
        entries,
    }
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct ParsedCsvSeed {
    pub title: String,
    pub artist: String,
    pub album: String,
    pub duration_ms: u64,
    pub raw_line: String,
}

fn detect_csv_delimiter(first_line: &str) -> char {
    let mut commas = 0usize;
    let mut semis = 0usize;
    let mut tabs = 0usize;
    let mut in_quotes = false;
    for ch in first_line.chars() {
        match ch {
            '"' => in_quotes = !in_quotes,
            ',' if !in_quotes => commas += 1,
            ';' if !in_quotes => semis += 1,
            '\t' if !in_quotes => tabs += 1,
            _ => {}
        }
    }
    if tabs > commas && tabs >= semis {
        '\t'
    } else if semis > commas {
        ';'
    } else {
        ','
    }
}

fn parse_csv_rows(content: &str, delimiter: char) -> Vec<Vec<String>> {
    let mut rows = Vec::new();
    let mut current_row = Vec::new();
    let mut field = String::new();
    let mut in_quotes = false;
    let mut chars = content.chars().peekable();

    while let Some(ch) = chars.next() {
        if in_quotes {
            if ch == '"' {
                if chars.peek() == Some(&'"') {
                    chars.next();
                    field.push('"');
                } else {
                    in_quotes = false;
                }
            } else {
                field.push(ch);
            }
        } else if ch == '"' {
            in_quotes = true;
        } else if ch == delimiter {
            current_row.push(std::mem::take(&mut field));
        } else if ch == '\n' {
            current_row.push(std::mem::take(&mut field));
            if current_row.iter().any(|c| !c.trim().is_empty()) {
                rows.push(std::mem::take(&mut current_row));
            } else {
                current_row.clear();
            }
        } else if ch != '\r' {
            field.push(ch);
        }
    }
    if !field.is_empty() || !current_row.is_empty() {
        current_row.push(field);
        if current_row.iter().any(|c| !c.trim().is_empty()) {
            rows.push(current_row);
        }
    }
    rows
}

fn find_column_index(headers: &[String], candidates: &[&str]) -> Option<usize> {
    for c in candidates {
        if let Some(idx) = headers.iter().position(|h| h == c) {
            return Some(idx);
        }
    }
    for c in candidates {
        if let Some(idx) = headers.iter().position(|h| h.contains(c)) {
            return Some(idx);
        }
    }
    None
}

fn parse_flexible_duration_ms(raw: &str) -> u64 {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return 0;
    }
    if let Ok(val) = trimmed.parse::<u64>() {
        return if val > 10_000 { val } else { val * 1000 };
    }
    let parts: Vec<&str> = trimmed.split(':').collect();
    if parts.len() == 2 {
        let m = parts[0].parse::<u64>().unwrap_or(0);
        let s = parts[1].parse::<u64>().unwrap_or(0);
        return (m * 60 + s) * 1000;
    }
    if parts.len() == 3 {
        let h = parts[0].parse::<u64>().unwrap_or(0);
        let m = parts[1].parse::<u64>().unwrap_or(0);
        let s = parts[2].parse::<u64>().unwrap_or(0);
        return (h * 3600 + m * 60 + s) * 1000;
    }
    0
}

/// RFC-4180 quote-aware CSV parser with delimiter auto-detection (`,`, `;`, `\t`).
pub fn parse_csv_internal(content: &str) -> Vec<ParsedCsvSeed> {
    let cleaned = strip_bom(content).trim();
    if cleaned.is_empty() {
        return Vec::new();
    }
    let first_line = cleaned.lines().next().unwrap_or("");
    let delimiter = detect_csv_delimiter(first_line);
    let rows = parse_csv_rows(cleaned, delimiter);
    if rows.len() < 2 {
        return Vec::new();
    }
    let headers: Vec<String> = rows[0].iter().map(|h| h.trim().to_lowercase()).collect();
    let title_idx = find_column_index(
        &headers,
        &[
            "track name",
            "title",
            "song",
            "track",
            "name",
            "название",
            "трек",
            "композиция",
        ],
    );
    let artist_idx = find_column_index(
        &headers,
        &[
            "artist name(s)",
            "artist name",
            "artists",
            "artist",
            "performer",
            "author",
            "исполнитель",
            "артист",
            "автор",
        ],
    );
    let album_idx = find_column_index(&headers, &["album name", "album", "release", "альбом"]);
    let duration_ms_idx = find_column_index(&headers, &["duration (ms)", "duration_ms", "durationms"]);
    let duration_idx = find_column_index(&headers, &["duration", "length", "длительность", "время"]);

    let mut seeds = Vec::with_capacity(rows.len() - 1);
    for row in rows.iter().skip(1) {
        if row.is_empty() {
            continue;
        }
        let cell = |idx: Option<usize>| -> &str {
            idx.and_then(|i| row.get(i)).map(|s| s.trim()).unwrap_or("")
        };
        let title = if title_idx.is_some() {
            cell(title_idx)
        } else {
            cell(Some(0))
        };
        let raw_artist = if artist_idx.is_some() {
            cell(artist_idx)
        } else if row.len() > 1 {
            cell(Some(1))
        } else {
            ""
        };
        let artist = raw_artist.split(';').next().unwrap_or("").trim();
        let album = cell(album_idx);
        let duration_ms = if duration_ms_idx.is_some() {
            cell(duration_ms_idx).parse::<u64>().unwrap_or(0)
        } else if duration_idx.is_some() {
            parse_flexible_duration_ms(cell(duration_idx))
        } else {
            0
        };
        if title.is_empty() {
            continue;
        }
        let raw_line = if !artist.is_empty() {
            format!("{artist} - {title}")
        } else {
            title.to_string()
        };
        seeds.push(ParsedCsvSeed {
            title: title.to_string(),
            artist: artist.to_string(),
            album: album.to_string(),
            duration_ms,
            raw_line,
        });
    }
    seeds
}

#[derive(Debug, Clone, Deserialize)]
pub struct BatchTrackItem {
    pub id: String,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub format: String,
    pub duration_ms: u64,
}

#[derive(Debug, Clone, Deserialize)]
pub struct BatchTrackRequest {
    pub items: Vec<BatchTrackItem>,
    #[serde(default)]
    pub query: String,
    #[serde(default)]
    pub sort_by: String,
    #[serde(default = "default_true")]
    pub ascending: bool,
    #[serde(default)]
    pub dedupe: bool,
}

fn default_true() -> bool {
    true
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct BatchTrackResponse {
    pub indices: Vec<usize>,
}

/// High-speed batch filter, deduplication, and sort over large libraries/queues.
/// Returns original indices so only integers cross back over the FFI boundary.
pub fn batch_process_tracks_internal(req: BatchTrackRequest) -> BatchTrackResponse {
    let q = req.query.trim().to_lowercase();
    let mut seen: Option<HashSet<&str>> = if req.dedupe {
        Some(HashSet::with_capacity(req.items.len()))
    } else {
        None
    };

    let lowered: Vec<(usize, String, String, String, String)> = req
        .items
        .iter()
        .enumerate()
        .filter_map(|(i, item)| {
            if let Some(ref mut set) = seen {
                if !set.insert(item.id.as_str()) {
                    return None;
                }
            }
            let title_l = item.title.to_lowercase();
            let artist_l = item.artist.to_lowercase();
            let album_l = item.album.to_lowercase();
            if !q.is_empty()
                && !title_l.contains(&q)
                && !artist_l.contains(&q)
                && !album_l.contains(&q)
            {
                return None;
            }
            let fmt_l = item.format.to_lowercase();
            Some((i, title_l, artist_l, album_l, fmt_l))
        })
        .collect();

    let mut rows = lowered;
    match req.sort_by.as_str() {
        "title" => rows.sort_unstable_by(|a, b| {
            let ord = a.1.cmp(&b.1).then_with(|| a.0.cmp(&b.0));
            if req.ascending { ord } else { ord.reverse() }
        }),
        "artist" => rows.sort_unstable_by(|a, b| {
            let ord = a.2.cmp(&b.2).then_with(|| a.1.cmp(&b.1));
            if req.ascending { ord } else { ord.reverse() }
        }),
        "album" => rows.sort_unstable_by(|a, b| {
            let ord = a.3.cmp(&b.3).then_with(|| a.1.cmp(&b.1));
            if req.ascending { ord } else { ord.reverse() }
        }),
        "format" => rows.sort_unstable_by(|a, b| {
            let ord = a.4.cmp(&b.4).then_with(|| a.1.cmp(&b.1));
            if req.ascending { ord } else { ord.reverse() }
        }),
        "duration" => rows.sort_unstable_by(|a, b| {
            let ord = req.items[a.0]
                .duration_ms
                .cmp(&req.items[b.0].duration_ms)
                .then_with(|| a.0.cmp(&b.0));
            if req.ascending { ord } else { ord.reverse() }
        }),
        _ => {}
    }

    BatchTrackResponse {
        indices: rows.into_iter().map(|r| r.0).collect(),
    }
}

/// Decodes real PCM samples via Symphonia (FLAC, MP3, OGG/Vorbis, AAC/M4A, WAV)
/// into a normalized waveform envelope (`0.08..1.0`) using O(1) bounded memory.
pub fn compute_waveform_symphonia(file_path: &str, num_bars: usize) -> Option<Vec<f32>> {
    let bars = num_bars.clamp(16, 512);
    let path = Path::new(file_path);
    let file = File::open(path).ok()?;
    let mss = MediaSourceStream::new(Box::new(file), Default::default());

    let mut hint = Hint::new();
    if let Some(ext) = path.extension().and_then(|e| e.to_str()) {
        hint.with_extension(ext);
    }

    let probed = symphonia::default::get_probe()
        .format(&hint, mss, &FormatOptions::default(), &MetadataOptions::default())
        .ok()?;
    let mut format = probed.format;

    let track = format
        .tracks()
        .iter()
        .find(|t| t.codec_params.codec != CODEC_TYPE_NULL)?;
    let track_id = track.id;

    // Symphonia 0.5 does not ship a built-in Opus decoder, so for Opus packets
    // (Ogg/MKV/WebM) derive a normalized energy envelope directly from packet sizes.
    if track.codec_params.codec == symphonia::core::codecs::CODEC_TYPE_OPUS {
        let mut sizes: Vec<f32> = Vec::with_capacity(512);
        while let Ok(packet) = format.next_packet() {
            if packet.track_id() != track_id {
                continue;
            }
            let len = packet.buf().len() as f32;
            if len > 0.0 {
                sizes.push(len.sqrt());
            }
        }
        return normalize_waveform_bars(&sizes, bars);
    }

    let mut decoder = symphonia::default::get_codecs()
        .make(&track.codec_params, &DecoderOptions::default())
        .ok()?;

    const MAX_BUCKETS: usize = 2048;
    let mut raw_rms: Vec<f32> = Vec::with_capacity(512);
    let mut sample_buf: Option<SampleBuffer<f32>> = None;

    loop {
        let packet = match format.next_packet() {
            Ok(p) => p,
            Err(SymphoniaError::IoError(err)) if err.kind() == std::io::ErrorKind::UnexpectedEof => {
                break;
            }
            Err(SymphoniaError::ResetRequired) => {
                decoder.reset();
                continue;
            }
            Err(_) => break,
        };
        if packet.track_id() != track_id {
            continue;
        }
        let decoded = match decoder.decode(&packet) {
            Ok(d) => d,
            Err(SymphoniaError::DecodeError(_)) => continue,
            Err(_) => break,
        };

        let spec = *decoded.spec();
        let channels = spec.channels.count().max(1);
        let frames = decoded.frames();
        if frames == 0 {
            continue;
        }

        let buf = sample_buf.get_or_insert_with(|| {
            SampleBuffer::<f32>::new(decoded.capacity() as u64, spec)
        });
        if buf.capacity() < frames * channels {
            *buf = SampleBuffer::<f32>::new(decoded.capacity() as u64, spec);
        }
        buf.copy_interleaved_ref(decoded);
        let samples = buf.samples();
        if samples.is_empty() {
            continue;
        }

        let mut sum_sq: f64 = 0.0;
        for &s in samples {
            let v = s as f64;
            sum_sq += v * v;
        }
        let rms = (sum_sq / samples.len() as f64).sqrt() as f32;
        raw_rms.push(rms);

        // Keep memory strictly bounded by coalescing pairs when exceeding MAX_BUCKETS
        if raw_rms.len() >= MAX_BUCKETS {
            let mut merged = Vec::with_capacity(MAX_BUCKETS / 2);
            for pair in raw_rms.chunks(2) {
                let avg = if pair.len() == 2 {
                    ((pair[0] * pair[0] + pair[1] * pair[1]) * 0.5).sqrt()
                } else {
                    pair[0]
                };
                merged.push(avg);
            }
            raw_rms = merged;
        }
    }

    if raw_rms.is_empty() {
        return None;
    }

    let mut peaks = Vec::with_capacity(bars);
    let len = raw_rms.len();
    for i in 0..bars {
        let start = (i * len) / bars;
        let end = (((i + 1) * len) / bars).max(start + 1).min(len);
        let mut sum_sq: f64 = 0.0;
        let count = end - start;
        for &v in &raw_rms[start..end] {
            let d = v as f64;
            sum_sq += d * d;
        }
        peaks.push((sum_sq / count as f64).sqrt() as f32);
    }

    let max_val = peaks.iter().copied().fold(0.0_f32, f32::max);
    if max_val <= 0.00001 {
        return Some(vec![0.10; bars]);
    }

    Some(
        peaks
            .into_iter()
            .map(|v| (v / max_val).powf(0.85).clamp(0.08, 1.0))
            .collect(),
    )
}

/// Computes a normalized waveform envelope (`0.08..1.0`) without spawning external tools.
/// Prefers real PCM decoding via Symphonia, falling back to WAV PCM / byte-energy envelope
/// for codecs not decoded by Symphonia (e.g. Opus in WebM/Ogg).
pub fn compute_waveform_internal(file_path: &str, num_bars: usize) -> Vec<f32> {
    let bars = num_bars.clamp(16, 512);
    if let Some(real_peaks) = compute_waveform_symphonia(file_path, bars) {
        return real_peaks;
    }
    let mut file = match File::open(file_path) {
        Ok(f) => f,
        Err(_) => return vec![0.25; bars],
    };
    let len = match file.metadata() {
        Ok(m) => m.len(),
        Err(_) => return vec![0.25; bars],
    };
    if len == 0 {
        return vec![0.25; bars];
    }

    let mut header = [0u8; 44];
    let header_read = file.read(&mut header).unwrap_or(0);
    let is_wav_pcm16 = header_read >= 44
        && &header[0..4] == b"RIFF"
        && &header[8..12] == b"WAVE"
        && u16::from_le_bytes([header[20], header[21]]) == 1
        && u16::from_le_bytes([header[34], header[35]]) == 16;

    let data_start: u64 = if is_wav_pcm16 { 44 } else { 0 };
    let data_len = len.saturating_sub(data_start);
    if data_len < 64 {
        return vec![0.25; bars];
    }

    let chunk_size = (data_len / bars as u64).max(1);
    let sample_cap: usize = 4096;
    let mut buf = vec![0u8; sample_cap];
    let mut peaks = Vec::with_capacity(bars);

    for i in 0..bars {
        let offset = data_start + (i as u64) * chunk_size;
        if file.seek(SeekFrom::Start(offset)).is_err() {
            peaks.push(0.2);
            continue;
        }
        let to_read = (chunk_size as usize).min(sample_cap);
        let read_bytes = file.read(&mut buf[..to_read]).unwrap_or(0);
        if read_bytes < 2 {
            peaks.push(0.15);
            continue;
        }

        if is_wav_pcm16 {
            let mut sum_sq: f64 = 0.0;
            let count = read_bytes / 2;
            for s in 0..count {
                let sample = i16::from_le_bytes([buf[s * 2], buf[s * 2 + 1]]) as f64 / 32768.0;
                sum_sq += sample * sample;
            }
            let rms = (sum_sq / count.max(1) as f64).sqrt() as f32;
            peaks.push(rms);
        } else {
            let mut acc: f64 = 0.0;
            let mut prev = buf[0] as f64;
            for &b in &buf[1..read_bytes] {
                let diff = (b as f64 - prev).abs();
                acc += diff;
                prev = b as f64;
            }
            let avg_diff = (acc / (read_bytes - 1).max(1) as f64) as f32;
            peaks.push(avg_diff);
        }
    }

    let max_val = peaks
        .iter()
        .copied()
        .fold(0.0_f32, f32::max)
        .max(0.0001);

    peaks
        .into_iter()
        .map(|v| (v / max_val).clamp(0.08, 1.0))
        .collect()
}

fn string_to_c_ptr(s: String) -> *mut c_char {
    CString::new(s)
        .unwrap_or_else(|_| CString::new("[]").unwrap())
        .into_raw()
}

#[no_mangle]
pub extern "C" fn sona_scan_directory(
    path_utf8: *const c_char,
    cover_cache_dir_utf8: *const c_char,
) -> *mut c_char {
    if path_utf8.is_null() {
        return string_to_c_ptr("[]".to_string());
    }
    let dir = unsafe { CStr::from_ptr(path_utf8).to_string_lossy().into_owned() };
    let cache = if cover_cache_dir_utf8.is_null() {
        None
    } else {
        Some(unsafe {
            CStr::from_ptr(cover_cache_dir_utf8)
                .to_string_lossy()
                .into_owned()
        })
    };

    let tracks = scan_directory_internal(&dir, cache.as_deref());
    let json = serde_json::to_string(&tracks).unwrap_or_else(|_| "[]".to_string());
    string_to_c_ptr(json)
}

#[no_mangle]
pub extern "C" fn sona_compute_waveform(path_utf8: *const c_char, num_bars: u32) -> *mut c_char {
    if path_utf8.is_null() {
        return string_to_c_ptr("[]".to_string());
    }
    let path = unsafe { CStr::from_ptr(path_utf8).to_string_lossy().into_owned() };
    let peaks = compute_waveform_internal(&path, num_bars as usize);
    let json = serde_json::to_string(&peaks).unwrap_or_else(|_| "[]".to_string());
    string_to_c_ptr(json)
}

#[no_mangle]
pub extern "C" fn sona_parse_lrc(raw_utf8: *const c_char) -> *mut c_char {
    if raw_utf8.is_null() {
        return string_to_c_ptr("[]".to_string());
    }
    let raw = unsafe { CStr::from_ptr(raw_utf8).to_string_lossy().into_owned() };
    let lines = parse_lrc_internal(&raw);
    let json = serde_json::to_string(&lines).unwrap_or_else(|_| "[]".to_string());
    string_to_c_ptr(json)
}

#[no_mangle]
pub extern "C" fn sona_parse_m3u(content_utf8: *const c_char) -> *mut c_char {
    if content_utf8.is_null() {
        return string_to_c_ptr("{\"title\":null,\"entries\":[]}".to_string());
    }
    let content = unsafe { CStr::from_ptr(content_utf8).to_string_lossy().into_owned() };
    let parsed = parse_m3u_internal(&content);
    let json = serde_json::to_string(&parsed)
        .unwrap_or_else(|_| "{\"title\":null,\"entries\":[]}".to_string());
    string_to_c_ptr(json)
}

#[no_mangle]
pub extern "C" fn sona_parse_csv(content_utf8: *const c_char) -> *mut c_char {
    if content_utf8.is_null() {
        return string_to_c_ptr("[]".to_string());
    }
    let content = unsafe { CStr::from_ptr(content_utf8).to_string_lossy().into_owned() };
    let seeds = parse_csv_internal(&content);
    let json = serde_json::to_string(&seeds).unwrap_or_else(|_| "[]".to_string());
    string_to_c_ptr(json)
}

#[no_mangle]
pub extern "C" fn sona_batch_process_tracks(req_utf8: *const c_char) -> *mut c_char {
    if req_utf8.is_null() {
        return string_to_c_ptr("{\"indices\":[]}".to_string());
    }
    let raw = unsafe { CStr::from_ptr(req_utf8).to_string_lossy().into_owned() };
    let req: BatchTrackRequest = match serde_json::from_str(&raw) {
        Ok(r) => r,
        Err(_) => return string_to_c_ptr("{\"indices\":[]}".to_string()),
    };
    let resp = batch_process_tracks_internal(req);
    let json = serde_json::to_string(&resp).unwrap_or_else(|_| "{\"indices\":[]}".to_string());
    string_to_c_ptr(json)
}

#[no_mangle]
pub extern "C" fn sona_free_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        unsafe {
            let _ = CString::from_raw(ptr);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::f32::consts::PI;
    use std::io::Write;

    fn write_test_wav(path: &Path, sample_rate: u32, seconds: f32) {
        let num_samples = (sample_rate as f32 * seconds) as u32;
        let data_size = num_samples * 2;
        let mut f = File::create(path).unwrap();
        f.write_all(b"RIFF").unwrap();
        f.write_all(&(36 + data_size).to_le_bytes()).unwrap();
        f.write_all(b"WAVEfmt ").unwrap();
        f.write_all(&16u32.to_le_bytes()).unwrap();
        f.write_all(&1u16.to_le_bytes()).unwrap(); // PCM
        f.write_all(&1u16.to_le_bytes()).unwrap(); // Mono
        f.write_all(&sample_rate.to_le_bytes()).unwrap();
        f.write_all(&(sample_rate * 2).to_le_bytes()).unwrap();
        f.write_all(&2u16.to_le_bytes()).unwrap();
        f.write_all(&16u16.to_le_bytes()).unwrap();
        f.write_all(b"data").unwrap();
        f.write_all(&data_size.to_le_bytes()).unwrap();

        for i in 0..num_samples {
            let t = i as f32 / sample_rate as f32;
            let amp = (t / seconds).sin();
            let sample = (amp * (2.0 * PI * 440.0 * t).sin() * 28000.0) as i16;
            f.write_all(&sample.to_le_bytes()).unwrap();
        }
    }

    #[test]
    fn scans_wav_and_computes_waveform() {
        let dir = std::env::temp_dir().join("sona_core_unit_test");
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let wav_path = dir.join("studio_test.wav");
        write_test_wav(&wav_path, 44100, 1.0);

        let tracks = scan_directory_internal(dir.to_str().unwrap(), None);
        assert_eq!(tracks.len(), 1);
        assert_eq!(tracks[0].title, "studio_test");
        assert_eq!(tracks[0].format, "WAV");
        assert_eq!(tracks[0].sample_rate, Some(44100));
        assert!(tracks[0].duration_ms >= 900);

        let peaks = compute_waveform_internal(wav_path.to_str().unwrap(), 64);
        assert_eq!(peaks.len(), 64);
        assert!(peaks.iter().all(|v| *v >= 0.08 && *v <= 1.0));
        // Middle of sine-envelope WAV should be louder than the edges
        assert!(peaks[32] > peaks[0]);

        let symphonia_peaks = compute_waveform_symphonia(wav_path.to_str().unwrap(), 48)
            .expect("symphonia should decode PCM WAV");
        assert_eq!(symphonia_peaks.len(), 48);
        assert!(symphonia_peaks[24] > symphonia_peaks[0]);

        // Dynamic range test: first half quiet, second half loud
        let dyn_path = dir.join("dynamic_test.wav");
        {
            let sample_rate: u32 = 44100;
            let num_samples = sample_rate * 2; // 2 seconds
            let data_size = num_samples * 2;
            let mut f = File::create(&dyn_path).unwrap();
            f.write_all(b"RIFF").unwrap();
            f.write_all(&(36 + data_size).to_le_bytes()).unwrap();
            f.write_all(b"WAVEfmt ").unwrap();
            f.write_all(&16u32.to_le_bytes()).unwrap();
            f.write_all(&1u16.to_le_bytes()).unwrap();
            f.write_all(&1u16.to_le_bytes()).unwrap();
            f.write_all(&sample_rate.to_le_bytes()).unwrap();
            f.write_all(&(sample_rate * 2).to_le_bytes()).unwrap();
            f.write_all(&2u16.to_le_bytes()).unwrap();
            f.write_all(&16u16.to_le_bytes()).unwrap();
            f.write_all(b"data").unwrap();
            f.write_all(&data_size.to_le_bytes()).unwrap();
            for i in 0..num_samples {
                let t = i as f32 / sample_rate as f32;
                let amp = if i < sample_rate { 1200.0 } else { 28000.0 };
                let sample = (amp * (2.0 * PI * 440.0 * t).sin()) as i16;
                f.write_all(&sample.to_le_bytes()).unwrap();
            }
        }
        let dyn_peaks = compute_waveform_symphonia(dyn_path.to_str().unwrap(), 32)
            .expect("symphonia should decode dynamic WAV");
        let quiet_avg: f32 = dyn_peaks[..14].iter().sum::<f32>() / 14.0;
        let loud_avg: f32 = dyn_peaks[18..].iter().sum::<f32>() / 14.0;
        assert!(loud_avg > quiet_avg * 4.0, "expected loud ({loud_avg}) >> quiet ({quiet_avg})");

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn scans_twenty_wavs_in_parallel() {
        let dir = std::env::temp_dir().join("sona_core_parallel_test");
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        for i in 0..20 {
            let wav_path = dir.join(format!("track_{i:02}.wav"));
            write_test_wav(&wav_path, 8000, 0.25);
        }
        let tracks = scan_directory_internal(dir.to_str().unwrap(), None);
        assert_eq!(tracks.len(), 20);
        for pair in tracks.windows(2) {
            assert!(pair[0].local_path <= pair[1].local_path);
        }
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn parses_lrc_m3u_and_csv() {
        let lrc = "[01:02.25] Third line\n[00:05.00][00:12.500] Repeated line\n[ar:Test]\n";
        let lines = parse_lrc_internal(lrc);
        assert_eq!(lines.len(), 3);
        assert_eq!(lines[0].timestamp_ms, 5_000);
        assert_eq!(lines[0].text, "Repeated line");
        assert_eq!(lines[1].timestamp_ms, 12_500);
        assert_eq!(lines[2].timestamp_ms, 62_250);
        assert_eq!(lines[2].text, "Third line");

        let m3u = "\u{feff}#EXTM3U\n#PLAYLIST:Studio Mix\n#EXTINF:215,Artist A - Song One\n/music/one.flac\n#EXTINF:180,Track Two\nhttps://example.com/two.mp3\n";
        let parsed_m3u = parse_m3u_internal(m3u);
        assert_eq!(parsed_m3u.title.as_deref(), Some("Studio Mix"));
        assert_eq!(parsed_m3u.entries.len(), 2);
        assert_eq!(parsed_m3u.entries[0].artist, "Artist A");
        assert_eq!(parsed_m3u.entries[0].title, "Song One");
        assert_eq!(parsed_m3u.entries[0].duration_ms, 215_000);
        assert_eq!(parsed_m3u.entries[1].title, "Track Two");

        let csv = "Track Name;Artist Name(s);Album Name;Duration (ms)\n\"Song, One\";\"Artist A; Artist B\";\"Album X\";210000\nSecond;;Album Y;180000\n";
        let seeds = parse_csv_internal(csv);
        assert_eq!(seeds.len(), 2);
        assert_eq!(seeds[0].title, "Song, One");
        assert_eq!(seeds[0].artist, "Artist A");
        assert_eq!(seeds[0].duration_ms, 210_000);
        assert_eq!(seeds[1].raw_line, "Second");
    }

    #[test]
    fn batch_processes_5000_tracks_with_filter_dedupe_and_sort() {
        let mut items = Vec::with_capacity(5000);
        for i in 0..5000 {
            items.push(BatchTrackItem {
                id: format!("t_{}", i % 4000),
                title: format!("Track {:04}", 5000 - i),
                artist: if i % 10 == 0 {
                    "Target Artist".to_string()
                } else {
                    format!("Artist {}", i % 50)
                },
                album: format!("Album {}", i % 20),
                format: if i % 2 == 0 { "FLAC" } else { "OPUS" }.to_string(),
                duration_ms: ((i % 300) * 1000) as u64,
            });
        }
        let sw = std::time::Instant::now();
        let resp = batch_process_tracks_internal(BatchTrackRequest {
            items,
            query: "target artist".to_string(),
            sort_by: "title".to_string(),
            ascending: true,
            dedupe: true,
        });
        let elapsed = sw.elapsed();
        assert_eq!(resp.indices.len(), 400);
        println!("rust_core batch_process 5000 tracks: {:?}", elapsed);
    }

    #[test]
    fn normalizes_opus_packet_energy_waveform() {
        let energy: Vec<f32> = (1..=200).map(|i| ((i % 20) + 1) as f32).collect();
        let bars = normalize_waveform_bars(&energy, 32).expect("bars");
        assert_eq!(bars.len(), 32);
        assert!(bars.iter().all(|&v| (0.08..=1.0).contains(&v)));
    }
}

fn normalize_waveform_bars(raw: &[f32], bars: usize) -> Option<Vec<f32>> {
    if raw.is_empty() || bars == 0 {
        return None;
    }
    let max_val = raw.iter().copied().fold(0.0_f32, f32::max);
    if max_val <= 0.0 {
        return None;
    }
    let mut out = Vec::with_capacity(bars);
    for i in 0..bars {
        let start = (i * raw.len()) / bars;
        let end = (((i + 1) * raw.len()) / bars).max(start + 1).min(raw.len());
        let avg = raw[start..end].iter().copied().sum::<f32>() / (end - start) as f32;
        out.push((avg / max_val).clamp(0.08, 1.0));
    }
    Some(out)
}
