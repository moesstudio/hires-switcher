use hires_core_rs::audio_file::inspect_audio_file;
use hires_core_rs::models::{DetectionMethod, TrackAudioFormat};
use std::path::{Path, PathBuf};

/// Extracts an explicit sample rate hint from media metadata strings such as `24-bit/192kHz` or `96 kHz`.
pub fn extract_rate_hint(text: &str) -> Option<u32> {
    let lower = text.to_ascii_lowercase();
    for token in lower.split(|c: char| !(c.is_ascii_alphanumeric() || c == '.')) {
        if token.is_empty() {
            continue;
        }
        if let Some(num) = token.strip_suffix("khz") {
            if let Ok(khz) = num.parse::<f64>() {
                let hz = (khz * 1000.0).round() as u32;
                if matches!(
                    hz,
                    44100 | 48000 | 88200 | 96000 | 176400 | 192000 | 352800 | 384000 | 768000
                ) {
                    return Some(hz);
                }
            }
        }
    }
    for rate in [
        768000u32, 384000, 352800, 192000, 176400, 96000, 88200, 48000, 44100,
    ] {
        if lower.contains(&rate.to_string()) {
            return Some(rate);
        }
    }
    None
}

/// Extracts a bit-depth hint such as `24-bit` or `16bit` from track titles/subtitles.
pub fn extract_bit_depth_hint(text: &str) -> Option<u16> {
    let lower = text.to_ascii_lowercase();
    if lower.contains("32-bit") || lower.contains("32bit") || lower.contains("32 bit") {
        Some(32)
    } else if lower.contains("24-bit") || lower.contains("24bit") || lower.contains("24 bit") {
        Some(24)
    } else if lower.contains("16-bit") || lower.contains("16bit") || lower.contains("16 bit") {
        Some(16)
    } else {
        None
    }
}

/// Attempts to build a `TrackAudioFormat` from a local file path or SMTC title/subtitle hints.
pub fn resolve_track_from_metadata(
    source_app: &str,
    title: &str,
    artist: &str,
    subtitle: &str,
    candidate_path: Option<&Path>,
) -> Option<TrackAudioFormat> {
    let display_title = if !artist.is_empty() && !title.is_empty() {
        format!("{artist} — {title}")
    } else if !title.is_empty() {
        title.to_string()
    } else {
        "Active Media".to_string()
    };

    if let Some(path) = candidate_path {
        if let Some(probed) = inspect_audio_file(path) {
            return Some(TrackAudioFormat {
                source_app: source_app.to_string(),
                track_title: display_title,
                sample_rate_hz: probed.sample_rate_hz,
                bit_depth: probed.bit_depth,
                detection_method: DetectionMethod::LocalFileHeader,
            });
        }
    }

    let combined = format!("{title} {subtitle} {artist}");
    let sample_rate_hz = extract_rate_hint(&combined)?;
    Some(TrackAudioFormat {
        source_app: source_app.to_string(),
        track_title: display_title,
        sample_rate_hz,
        bit_depth: extract_bit_depth_hint(&combined),
        detection_method: DetectionMethod::MediaSession,
    })
}

/// Normalizes a Windows AUMID (`SpotifyAB.SpotifyMusic_...`) or `.exe` path into a short player label.
pub fn friendly_source_name(aumid: &str) -> String {
    let trimmed = aumid.trim();
    if trimmed.is_empty() {
        return "Windows Media".to_string();
    }
    let lower = trimmed.to_ascii_lowercase();
    if lower.contains("spotify") {
        return "Spotify".to_string();
    }
    if lower.contains("tidal") {
        return "TIDAL".to_string();
    }
    if lower.contains("qobuz") {
        return "Qobuz".to_string();
    }
    if lower.contains("foobar2000") {
        return "foobar2000".to_string();
    }
    if lower.contains("musicbee") {
        return "MusicBee".to_string();
    }
    if lower.contains("applemusic") {
        return "Apple Music".to_string();
    }
    if lower.contains("vlc") {
        return "VLC".to_string();
    }
    if lower.contains("chrome") || lower.contains("msedge") || lower.contains("firefox") {
        return "Web Browser".to_string();
    }

    PathBuf::from(trimmed)
        .file_stem()
        .and_then(|s| s.to_str())
        .map(|s| s.split('!').next().unwrap_or(s).to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| trimmed.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use tempfile::TempDir;

    #[test]
    fn parses_title_and_bit_depth_hints() {
        let track = resolve_track_from_metadata(
            "TIDAL",
            "Blue Train [24-bit/192kHz]",
            "John Coltrane",
            "",
            None,
        )
        .unwrap();
        assert_eq!(track.sample_rate_hz, 192_000);
        assert_eq!(track.bit_depth, Some(24));
        assert_eq!(track.detection_method, DetectionMethod::MediaSession);
    }

    #[test]
    fn probes_local_wav_over_title_hints() {
        let dir = TempDir::new().unwrap();
        let wav_path = dir.path().join("master.wav");
        let mut wav = Vec::new();
        wav.extend_from_slice(b"RIFF");
        wav.extend_from_slice(&36u32.to_le_bytes());
        wav.extend_from_slice(b"WAVEfmt ");
        wav.extend_from_slice(&16u32.to_le_bytes());
        wav.extend_from_slice(&1u16.to_le_bytes());
        wav.extend_from_slice(&2u16.to_le_bytes());
        wav.extend_from_slice(&88_200u32.to_le_bytes());
        wav.extend_from_slice(&(88_200u32 * 6).to_le_bytes());
        wav.extend_from_slice(&6u16.to_le_bytes());
        wav.extend_from_slice(&24u16.to_le_bytes());
        fs::write(&wav_path, &wav).unwrap();

        let track = resolve_track_from_metadata(
            "foobar2000",
            "Track",
            "Artist",
            "",
            Some(&wav_path),
        )
        .unwrap();
        assert_eq!(track.sample_rate_hz, 88_200);
        assert_eq!(track.bit_depth, Some(24));
        assert_eq!(track.detection_method, DetectionMethod::LocalFileHeader);
    }

    #[test]
    fn normalizes_windows_aumids() {
        assert_eq!(
            friendly_source_name("SpotifyAB.SpotifyMusic_zpdnekdrzrea0!Spotify"),
            "Spotify"
        );
        assert_eq!(friendly_source_name("C:\\Program Files\\foobar2000\\foobar2000.exe"), "foobar2000");
    }
}
