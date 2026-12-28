use lofty::config::ParseOptions;
use lofty::file::{AudioFile, TaggedFileExt};
use lofty::probe::Probe;
use lofty::tag::Accessor;
use serde::Serialize;
use std::ffi::{CStr, CString};
use std::fs::{self, File};
use std::io::{Read, Seek, SeekFrom};
use std::os::raw::c_char;
use std::path::Path;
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

    let mut results = Vec::new();
    for entry in WalkDir::new(root)
        .follow_links(false)
        .into_iter()
        .filter_map(|e| e.ok())
    {
        let p = entry.path();
        if p.is_file() && is_audio_file(p) {
            if let Some(track) = read_single_file(p, cache) {
                results.push(track);
            }
        }
    }
    results.sort_by(|a, b| a.local_path.cmp(&b.local_path));
    results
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
}
