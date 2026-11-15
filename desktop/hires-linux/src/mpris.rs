use hires_core_rs::audio_file::inspect_audio_file;
use hires_core_rs::models::{DetectionMethod, TrackAudioFormat};
use std::io::{BufRead, BufReader};
use std::path::PathBuf;
use std::process::{Command, Stdio};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MprisMetadataEvent {
    pub player_name: String,
    pub track_title: String,
    pub track_url: Option<String>,
    pub sample_rate_hint_hz: Option<u32>,
    pub bit_depth_hint: Option<u16>,
    pub is_playing: bool,
}

impl MprisMetadataEvent {
    pub fn to_track_format(&self) -> Option<TrackAudioFormat> {
        if !self.is_playing {
            return None;
        }
        if let Some(url) = &self.track_url {
            if let Some(path) = file_url_to_path(url) {
                if let Some(probed) = inspect_audio_file(&path) {
                    return Some(TrackAudioFormat {
                        source_app: self.player_name.clone(),
                        track_title: if self.track_title.is_empty() {
                            path.file_name()
                                .map(|n| n.to_string_lossy().into_owned())
                                .unwrap_or_else(|| "Local Track".to_string())
                        } else {
                            self.track_title.clone()
                        },
                        sample_rate_hz: probed.sample_rate_hz,
                        bit_depth: probed.bit_depth,
                        detection_method: DetectionMethod::LocalFileHeader,
                    });
                }
            }
        }

        let hz = self.sample_rate_hint_hz?;
        Some(TrackAudioFormat {
            source_app: self.player_name.clone(),
            track_title: self.track_title.clone(),
            sample_rate_hz: hz,
            bit_depth: self.bit_depth_hint,
            detection_method: DetectionMethod::MediaSession,
        })
    }
}

/// Decodes a `file://...` URI (RFC 8089) with `%XX` percent escapes to a local `PathBuf`.
pub fn file_url_to_path(uri: &str) -> Option<PathBuf> {
    let raw = uri.strip_prefix("file://")?;
    let path_part = raw.strip_prefix("localhost").unwrap_or(raw);
    if !path_part.starts_with('/') {
        return None;
    }
    let decoded = percent_decode(path_part);
    #[cfg(windows)]
    {
        let trimmed = decoded.strip_prefix('/').unwrap_or(&decoded);
        if trimmed.as_bytes().get(1) == Some(&b':') {
            return Some(PathBuf::from(trimmed.replace('/', "\\")));
        }
    }
    Some(PathBuf::from(decoded))
}

fn percent_decode(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0usize;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            if let Ok(hex_str) = std::str::from_utf8(&bytes[i + 1..i + 3]) {
                if let Ok(byte) = u8::from_str_radix(hex_str, 16) {
                    out.push(byte);
                    i += 3;
                    continue;
                }
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// Parses title hints such as `[24-bit/96kHz]`, `192kHz`, `88.2 kHz`, `44100 Hz`.
pub fn extract_rate_hint_from_text(text: &str) -> Option<u32> {
    let lower = text.to_ascii_lowercase();
    for token in lower.split(|c: char| !(c.is_ascii_alphanumeric() || c == '.')) {
        if token.is_empty() {
            continue;
        }
        if let Some(num) = token.strip_suffix("khz") {
            if let Ok(khz) = num.parse::<f64>() {
                let hz = (khz * 1000.0).round() as u32;
                if matches!(hz, 44100 | 48000 | 88200 | 96000 | 176400 | 192000 | 352800 | 384000 | 768000) {
                    return Some(hz);
                }
            }
        }
    }
    for rate in [768000u32, 384000, 352800, 192000, 176400, 96000, 88200, 48000, 44100] {
        if lower.contains(&rate.to_string()) {
            return Some(rate);
        }
    }
    None
}

/// Parses one `dbus-monitor` signal block emitted on `/org/mpris/MediaPlayer2`.
pub fn parse_dbus_monitor_block(block: &str) -> Option<MprisMetadataEvent> {
    if !block.contains("org.mpris.MediaPlayer2.Player") {
        return None;
    }

    let mut sender_name = "MPRIS Player".to_string();
    let mut track_title = String::new();
    let mut artist = String::new();
    let mut track_url: Option<String> = None;
    let mut is_playing = true;

    let lines: Vec<&str> = block.lines().collect();
    for i in 0..lines.len() {
        let trimmed = lines[i].trim();
        if trimmed.starts_with("signal ") {
            if let Some(pos) = trimmed.find("sender=") {
                let after = &trimmed[pos + 7..];
                let raw = after.split_whitespace().next().unwrap_or("");
                if !raw.is_empty() && !raw.starts_with(':') {
                    sender_name = raw.rsplit('.').next().unwrap_or(raw).to_string();
                }
            }
        } else if trimmed.contains("string \"xesam:url\"") {
            if let Some(val) = find_next_quoted_string(&lines[i + 1..], "variant") {
                track_url = Some(val);
            }
        } else if trimmed.contains("string \"xesam:title\"") {
            if let Some(val) = find_next_quoted_string(&lines[i + 1..], "variant") {
                track_title = val;
            }
        } else if trimmed.contains("string \"xesam:artist\"") {
            if let Some(val) = find_next_quoted_string(&lines[i + 1..], "string \"") {
                artist = val;
            }
        } else if trimmed.contains("string \"PlaybackStatus\"") {
            if let Some(status) = find_next_quoted_string(&lines[i + 1..], "variant") {
                is_playing = status.eq_ignore_ascii_case("Playing");
            }
        } else if trimmed.contains("string \"Identity\"") {
            if let Some(id) = find_next_quoted_string(&lines[i + 1..], "variant") {
                if !id.is_empty() {
                    sender_name = id;
                }
            }
        }
    }

    if track_url.is_none() && track_title.is_empty() {
        return None;
    }

    let full_title = if !artist.is_empty() && !track_title.is_empty() {
        format!("{artist} — {track_title}")
    } else {
        track_title
    };

    let sample_rate_hint_hz = extract_rate_hint_from_text(&full_title);
    Some(MprisMetadataEvent {
        player_name: sender_name,
        track_title: full_title,
        track_url,
        sample_rate_hint_hz,
        bit_depth_hint: None,
        is_playing,
    })
}

fn find_next_quoted_string(lines: &[&str], filter: &str) -> Option<String> {
    for line in lines.iter().take(4) {
        let t = line.trim();
        if t.contains(filter) {
            if let Some(start) = t.find('"') {
                if let Some(end) = t.rfind('"') {
                    if end > start {
                        return Some(t[start + 1..end].to_string());
                    }
                }
            }
        }
    }
    None
}

/// Runs `dbus-monitor --session` blocking line reader (zero polling) and invokes `on_event` on track changes.
pub fn listen_mpris_forever<F>(mut on_event: F) -> Result<(), String>
where
    F: FnMut(MprisMetadataEvent),
{
    let mut child = Command::new("dbus-monitor")
        .args([
            "--session",
            "type='signal',interface='org.freedesktop.DBus.Properties',member='PropertiesChanged',path='/org/mpris/MediaPlayer2'",
        ])
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|err| format!("Failed to start dbus-monitor: {err}"))?;

    let stdout = child
        .stdout
        .take()
        .ok_or_else(|| "dbus-monitor missing stdout pipe".to_string())?;
    let reader = BufReader::new(stdout);
    let mut block = String::new();

    for line in reader.lines() {
        let line = match line {
            Ok(l) => l,
            Err(_) => break,
        };
        if line.starts_with("signal ") && !block.is_empty() {
            if let Some(ev) = parse_dbus_monitor_block(&block) {
                on_event(ev);
            }
            block.clear();
        }
        block.push_str(&line);
        block.push('\n');
    }

    if !block.is_empty() {
        if let Some(ev) = parse_dbus_monitor_block(&block) {
            on_event(ev);
        }
    }
    let _ = child.wait();
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use tempfile::TempDir;

    #[test]
    fn parses_mpris_block_and_probes_local_flac_file() {
        let dir = TempDir::new().unwrap();
        let track_path = dir.path().join("96kHz Test.flac");

        // Build minimal 96 kHz / 24-bit FLAC STREAMINFO header.
        let mut flac = Vec::new();
        flac.extend_from_slice(b"fLaC");
        flac.push(0x80);
        flac.extend_from_slice(&[0, 0, 34]);
        flac.extend_from_slice(&[0u8; 10]);
        let packed: u32 = (96_000 << 12) | (1 << 9) | ((24 - 1) << 4);
        flac.extend_from_slice(&packed.to_be_bytes());
        flac.extend_from_slice(&[0u8; 20]);
        fs::write(&track_path, &flac).unwrap();

        let normalized_path = track_path.to_string_lossy().replace('\\', "/").replace(' ', "%20");
        let file_url = if normalized_path.starts_with('/') {
            format!("file://{normalized_path}")
        } else {
            format!("file:///{normalized_path}")
        };
        let block = format!(
            r#"signal time=1731670000.123 sender=org.mpris.MediaPlayer2.strawberry -> destination=(null destination) serial=42 path=/org/mpris/MediaPlayer2; interface=org.freedesktop.DBus.Properties; member=PropertiesChanged
   string "org.mpris.MediaPlayer2.Player"
   array [
      dict entry(
         string "PlaybackStatus"
         variant             string "Playing"
      )
      dict entry(
         string "Metadata"
         variant             array [
               dict entry(
                  string "xesam:title"
                  variant                      string "Nocturne in HiRes"
               )
               dict entry(
                  string "xesam:artist"
                  variant                      array [
                        string "Cayin Studio"
                     ]
               )
               dict entry(
                  string "xesam:url"
                  variant                      string "{file_url}"
               )
            ]
      )
   ]"#
        );

        let event = parse_dbus_monitor_block(&block).expect("event parsed");
        assert_eq!(event.player_name, "strawberry");
        let track = event.to_track_format().expect("track probed");
        assert_eq!(track.sample_rate_hz, 96_000);
        assert_eq!(track.bit_depth, Some(24));
        assert_eq!(track.detection_method, DetectionMethod::LocalFileHeader);
        assert_eq!(track.track_title, "Cayin Studio — Nocturne in HiRes");
    }
}
