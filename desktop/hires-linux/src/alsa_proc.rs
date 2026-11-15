use hires_core_rs::models::{SupportedFormat, TransportType};
use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::path::Path;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AlsaCardInfo {
    pub card_index: u32,
    pub short_name: String,
    pub long_name: String,
    pub transport: TransportType,
    pub supported_formats: Vec<SupportedFormat>,
    pub active_sample_rate_hz: u32,
    pub active_bit_depth: Option<u16>,
    pub is_playing: bool,
}

pub fn read_asound_cards(asound_root: &Path) -> BTreeMap<u32, AlsaCardInfo> {
    let cards_text = fs::read_to_string(asound_root.join("cards")).unwrap_or_default();
    let mut cards = parse_asound_cards_text(&cards_text);

    for (&card_idx, info) in &mut cards {
        let card_dir = asound_root.join(format!("card{card_idx}"));
        if !card_dir.exists() {
            continue;
        }

        // Inspect USB Audio / Playback `stream*` descriptors.
        let mut collected_formats = BTreeMap::<(u32, u16), SupportedFormat>::new();
        if let Ok(entries) = fs::read_dir(&card_dir) {
            for entry in entries.flatten() {
                let name = entry.file_name().to_string_lossy().to_string();
                if name.starts_with("stream") {
                    if let Ok(stream_text) = fs::read_to_string(entry.path()) {
                        let parsed = parse_usb_stream_text(&stream_text);
                        if parsed.is_running {
                            info.is_playing = true;
                        }
                        if parsed.momentary_rate_hz > 0 && info.active_sample_rate_hz == 0 {
                            info.active_sample_rate_hz = parsed.momentary_rate_hz;
                        }
                        if parsed.active_bit_depth.is_some() && info.active_bit_depth.is_none() {
                            info.active_bit_depth = parsed.active_bit_depth;
                        }
                        for fmt in parsed.supported_formats {
                            collected_formats.insert((fmt.sample_rate_hz, fmt.bit_depth), fmt);
                        }
                    }
                } else if name.starts_with("pcm") && name.ends_with('p') {
                    // Inspect `pcmXp/sub0/hw_params`
                    if let Ok(pcm_entries) = fs::read_dir(entry.path()) {
                        for sub in pcm_entries.flatten() {
                            let sub_name = sub.file_name().to_string_lossy().to_string();
                            if sub_name.starts_with("sub") {
                                if let Ok(hw_text) = fs::read_to_string(sub.path().join("hw_params")) {
                                    if let Some((rate, depth)) = parse_hw_params(&hw_text) {
                                        info.is_playing = true;
                                        info.active_sample_rate_hz = rate;
                                        if depth.is_some() {
                                            info.active_bit_depth = depth;
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        if !collected_formats.is_empty() {
            info.supported_formats = collected_formats.into_values().collect();
        }
    }

    cards
}

pub fn parse_asound_cards_text(text: &str) -> BTreeMap<u32, AlsaCardInfo> {
    let mut cards = BTreeMap::new();
    let lines: Vec<&str> = text.lines().collect();
    let mut i = 0usize;

    while i < lines.len() {
        let line = lines[i].trim();
        if let Some((idx_str, rest)) = line.split_once('[') {
            if let Ok(card_index) = idx_str.trim().parse::<u32>() {
                let short_name = rest
                    .split_once("]:")
                    .map(|(id, desc)| {
                        let desc = desc.trim();
                        if desc.is_empty() {
                            id.trim().to_string()
                        } else {
                            desc.to_string()
                        }
                    })
                    .unwrap_or_else(|| line.to_string());

                let long_name = lines
                    .get(i + 1)
                    .map(|next| next.trim().to_string())
                    .filter(|next| !next.is_empty() && !next.chars().next().is_some_and(|c| c.is_ascii_digit()))
                    .unwrap_or_else(|| short_name.clone());

                let transport = infer_transport(&format!("{short_name} {long_name}"));
                cards.insert(
                    card_index,
                    AlsaCardInfo {
                        card_index,
                        short_name,
                        long_name,
                        transport,
                        supported_formats: Vec::new(),
                        active_sample_rate_hz: 0,
                        active_bit_depth: None,
                        is_playing: false,
                    },
                );
            }
        }
        i += 1;
    }

    cards
}

#[derive(Debug, Default, PartialEq, Eq)]
pub struct ParsedUsbStream {
    pub is_running: bool,
    pub momentary_rate_hz: u32,
    pub active_bit_depth: Option<u16>,
    pub supported_formats: Vec<SupportedFormat>,
}

pub fn parse_usb_stream_text(text: &str) -> ParsedUsbStream {
    let mut result = ParsedUsbStream::default();
    let mut in_playback = false;
    let mut current_rates: Vec<u32> = Vec::new();
    let mut current_bits: Option<u16> = None;
    let mut unique = BTreeSet::<(u32, u16)>::new();

    for raw_line in text.lines() {
        let trimmed = raw_line.trim();
        if trimmed == "Playback:" {
            in_playback = true;
            continue;
        }
        if trimmed == "Capture:" {
            flush_altset(&mut unique, &current_rates, current_bits);
            current_rates.clear();
            current_bits = None;
            in_playback = false;
            continue;
        }
        if !in_playback {
            continue;
        }

        if trimmed.starts_with("Status:") && trimmed.contains("Running") {
            result.is_running = true;
        } else if let Some(rest) = trimmed.strip_prefix("Momentary freq =") {
            if let Some(hz) = rest.split_whitespace().next().and_then(|s| s.parse::<u32>().ok()) {
                result.momentary_rate_hz = hz;
            }
        } else if trimmed.starts_with("Interface ") || trimmed.starts_with("Altset ") {
            flush_altset(&mut unique, &current_rates, current_bits);
            if trimmed.starts_with("Altset ") {
                current_rates.clear();
                current_bits = None;
            }
        } else if let Some(rest) = trimmed.strip_prefix("Format:") {
            if current_bits.is_none() {
                current_bits = bit_depth_from_alsa_format(rest.trim());
            }
        } else if let Some(rest) = trimmed.strip_prefix("Bits:") {
            if let Ok(bits) = rest.trim().parse::<u16>() {
                current_bits = Some(bits);
                if result.is_running && result.active_bit_depth.is_none() {
                    result.active_bit_depth = Some(bits);
                }
            }
        } else if let Some(rest) = trimmed.strip_prefix("Rates:") {
            current_rates.clear();
            for token in rest.split(',') {
                let first = token.trim().split_whitespace().next().unwrap_or("");
                if let Ok(hz) = first.parse::<u32>() {
                    if hz > 0 {
                        current_rates.push(hz);
                    }
                }
            }
        }
    }

    flush_altset(&mut unique, &current_rates, current_bits);
    result.supported_formats = unique
        .into_iter()
        .map(|(sample_rate_hz, bit_depth)| SupportedFormat {
            sample_rate_hz,
            bit_depth,
        })
        .collect();
    result
}

pub fn parse_hw_params(text: &str) -> Option<(u32, Option<u16>)> {
    let trimmed = text.trim();
    if trimmed.is_empty() || trimmed == "closed" {
        return None;
    }

    let mut rate_hz: Option<u32> = None;
    let mut bit_depth: Option<u16> = None;
    for line in trimmed.lines() {
        let l = line.trim();
        if let Some(rest) = l.strip_prefix("rate:") {
            rate_hz = rest.split_whitespace().next().and_then(|s| s.parse::<u32>().ok());
        } else if let Some(rest) = l.strip_prefix("format:") {
            bit_depth = bit_depth_from_alsa_format(rest.trim());
        }
    }

    rate_hz.map(|r| (r, bit_depth))
}

pub fn bit_depth_from_alsa_format(fmt: &str) -> Option<u16> {
    let upper = fmt.to_ascii_uppercase();
    if upper.contains("S32") || upper.contains("FLOAT_LE") || upper.contains("FLOAT64") || upper.contains("U32") {
        Some(32)
    } else if upper.contains("S24") || upper.contains("U24") {
        Some(24)
    } else if upper.contains("S16") || upper.contains("U16") {
        Some(16)
    } else if upper.contains("S8") || upper.contains("U8") {
        Some(8)
    } else {
        None
    }
}

pub fn infer_transport(description: &str) -> TransportType {
    let lower = description.to_ascii_lowercase();
    if lower.contains("usb") || lower.contains("cayin") || lower.contains("dac") {
        TransportType::Usb
    } else if lower.contains("bluetooth") || lower.contains("bluez") {
        TransportType::Bluetooth
    } else if lower.contains("hdmi") || lower.contains("displayport") {
        TransportType::HdmiDisplayPort
    } else if lower.contains("hda") || lower.contains("alc") || lower.contains("sof") || lower.contains("built-in") {
        TransportType::BuiltIn
    } else if lower.contains("null") || lower.contains("dummy") || lower.contains("virtual") {
        TransportType::Virtual
    } else {
        TransportType::Unknown
    }
}

fn flush_altset(
    out: &mut BTreeSet<(u32, u16)>,
    rates: &[u32],
    bits: Option<u16>,
) {
    let depth = bits.unwrap_or(24);
    for &rate in rates {
        out.insert((rate, depth));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::TempDir;

    #[test]
    fn parses_alsa_usb_stream_and_hw_params() {
        let dir = TempDir::new().unwrap();
        let root = dir.path();

        fs::write(
            root.join("cards"),
            r#" 0 [PCH            ]: HDA-Intel - HDA Intel PCH
                      HDA Intel PCH at 0xdf220000 irq 135
 1 [RU3            ]: USB-Audio - Cayin RU3 (U2)
                      Cayin Cayin RU3 (U2) at usb-0000:00:14.0-2, high speed
"#,
        )
        .unwrap();

        let card1 = root.join("card1");
        fs::create_dir_all(card1.join("pcm0p/sub0")).unwrap();
        fs::write(
            card1.join("stream0"),
            r#"Cayin RU3 (U2) at usb-0000:00:14.0-2, high speed : USB Audio

Playback:
  Status: Running
    Interface = 1
    Altset = 1
    Momentary freq = 96000 Hz (0x60.0000)
  Interface 1
    Altset 1
    Format: S32_LE
    Channels: 2
    Rates: 44100, 48000, 88200, 96000, 176400, 192000, 352800, 384000
    Bits: 32
  Interface 1
    Altset 2
    Format: S24_3LE
    Channels: 2
    Rates: 44100, 48000, 96000, 192000
    Bits: 24
"#,
        )
        .unwrap();
        fs::write(
            card1.join("pcm0p/sub0/hw_params"),
            "access: MMAP_INTERLEAVED\nformat: S32_LE\nchannels: 2\nrate: 96000 (96000/1)\n",
        )
        .unwrap();

        let cards = read_asound_cards(root);
        assert_eq!(cards.len(), 2);
        let ru3 = cards.get(&1).expect("card1 missing");
        assert_eq!(ru3.transport, TransportType::Usb);
        assert!(ru3.is_playing);
        assert_eq!(ru3.active_sample_rate_hz, 96_000);
        assert_eq!(ru3.active_bit_depth, Some(32));
        assert!(ru3
            .supported_formats
            .iter()
            .any(|f| f.sample_rate_hz == 384_000 && f.bit_depth == 32));
        assert!(ru3
            .supported_formats
            .iter()
            .any(|f| f.sample_rate_hz == 192_000 && f.bit_depth == 24));
    }

    #[test]
    fn closed_hw_params_returns_none() {
        assert_eq!(parse_hw_params("closed\n"), None);
    }
}
