use crate::alsa_proc::{bit_depth_from_alsa_format, infer_transport, read_asound_cards, AlsaCardInfo};
use hires_core_rs::coordinator::{ApplyResult, AudioBackend};
use hires_core_rs::models::{AudioOutputDevice, SupportedFormat, TransportType};
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet};
use std::path::Path;
use std::process::Command;

#[derive(Debug, Default)]
pub struct PipeWireMetadata {
    pub default_sink_name: Option<String>,
    pub current_rate_hz: u32,
    pub forced_rate_hz: u32,
    pub allowed_rates_hz: Vec<u32>,
}

pub struct LinuxAudioBackend {
    asound_root: std::path::PathBuf,
}

impl Default for LinuxAudioBackend {
    fn default() -> Self {
        Self {
            asound_root: Path::new("/proc/asound").to_path_buf(),
        }
    }
}

#[cfg(test)]
#[allow(dead_code)]
impl LinuxAudioBackend {
    pub fn with_asound_root(asound_root: impl AsRef<Path>) -> Self {
        Self {
            asound_root: asound_root.as_ref().to_path_buf(),
        }
    }
}

impl LinuxAudioBackend {
    pub fn current_clock_metadata(&self) -> Result<PipeWireMetadata, String> {
        let raw = run_command_stdout("pw-dump", &["Metadata"])?;
        parse_pw_dump_metadata(&raw)
    }

    pub fn reset_clock_rate(&self) -> Result<(), String> {
        run_pw_metadata_set("clock.force-rate", "0")
    }
}

impl AudioBackend for LinuxAudioBackend {
    fn list_output_devices(&mut self) -> Result<Vec<AudioOutputDevice>, String> {
        let alsa_cards = read_asound_cards(&self.asound_root);

        match run_command_stdout("pw-dump", &[]) {
            Ok(json_text) => {
                let devices = parse_pw_dump_outputs(&json_text, &alsa_cards)?;
                if !devices.is_empty() {
                    return Ok(devices);
                }
            }
            Err(err) => {
                if alsa_cards.is_empty() {
                    return Err(err);
                }
            }
        }

        // Pure ALSA procfs fallback when PipeWire isn't running yet or in container environments.
        Ok(alsa_cards_to_devices(&alsa_cards))
    }

    fn apply_format(
        &mut self,
        device_id: &str,
        sample_rate_hz: u32,
        bit_depth: Option<u16>,
    ) -> Result<ApplyResult, String> {
        // Ensure target rate exists in PipeWire allowed-rates if needed, then force clock rate.
        let standard_rates = [44100u32, 48000, 88200, 96000, 176400, 192000, 352800, 384000, 705600, 768000];
        let mut allowed: BTreeSet<u32> = standard_rates.into_iter().collect();
        allowed.insert(sample_rate_hz);
        let allowed_csv: Vec<String> = allowed.iter().map(|r| r.to_string()).collect();
        let allowed_value = format!("[ {} ]", allowed_csv.join(" "));

        // Setting clock.allowed-rates may fail on older PipeWire versions; ignore non-fatal rejection there
        // while requiring `clock.force-rate` to succeed.
        let _ = run_pw_metadata_set("clock.allowed-rates", &allowed_value);
        run_pw_metadata_set("clock.force-rate", &sample_rate_hz.to_string())?;

        // Re-read ALSA/PipeWire state to verify what rate settled on hardware when possible.
        let mut settled_rate = sample_rate_hz;
        let mut settled_depth = bit_depth;
        if let Ok(devices) = self.list_output_devices() {
            if let Some(dev) = devices.iter().find(|d| d.id == device_id).or_else(|| devices.iter().find(|d| d.is_default)) {
                if dev.current_sample_rate_hz > 0 {
                    settled_rate = dev.current_sample_rate_hz;
                }
                if dev.current_bit_depth.is_some() {
                    settled_depth = dev.current_bit_depth;
                }
            }
        }

        Ok(ApplyResult {
            applied_rate_hz: settled_rate,
            applied_bit_depth: settled_depth,
        })
    }
}

pub fn parse_pw_dump_metadata(json_text: &str) -> Result<PipeWireMetadata, String> {
    let items: Vec<Value> = serde_json::from_str(json_text)
        .map_err(|err| format!("Failed to parse pw-dump metadata JSON: {err}"))?;
    Ok(extract_metadata_from_values(&items))
}

pub fn parse_pw_dump_outputs(
    json_text: &str,
    alsa_cards: &BTreeMap<u32, AlsaCardInfo>,
) -> Result<Vec<AudioOutputDevice>, String> {
    let items: Vec<Value> = serde_json::from_str(json_text)
        .map_err(|err| format!("Failed to parse pw-dump JSON: {err}"))?;

    let metadata = extract_metadata_from_values(&items);
    let mut devices = Vec::new();

    for item in &items {
        if item.get("type").and_then(Value::as_str) != Some("PipeWire:Interface:Node") {
            continue;
        }
        let Some(info) = item.get("info") else {
            continue;
        };
        let Some(props) = info.get("props") else {
            continue;
        };
        if props.get("media.class").and_then(Value::as_str) != Some("Audio/Sink") {
            continue;
        }

        let node_name = props
            .get("node.name")
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_string();
        let display_name = props
            .get("node.description")
            .or_else(|| props.get("node.nick"))
            .or_else(|| props.get("alsa.card_name"))
            .and_then(Value::as_str)
            .unwrap_or(&node_name)
            .to_string();

        let id = if node_name.is_empty() {
            format!("pw:{}", item.get("id").and_then(Value::as_u64).unwrap_or(0))
        } else {
            format!("pw:{node_name}")
        };

        let alsa_card_idx = props
            .get("alsa.card")
            .and_then(|v| v.as_u64().or_else(|| v.as_str().and_then(|s| s.parse().ok())))
            .map(|n| n as u32);
        let alsa_info = alsa_card_idx.and_then(|idx| alsa_cards.get(&idx));

        let transport = props
            .get("device.bus")
            .and_then(Value::as_str)
            .map(|bus| match bus {
                "usb" => TransportType::Usb,
                "bluetooth" => TransportType::Bluetooth,
                "pci" => infer_transport(&display_name),
                _ => infer_transport(&display_name),
            })
            .or_else(|| alsa_info.map(|c| c.transport))
            .unwrap_or_else(|| infer_transport(&display_name));

        let is_default = metadata
            .default_sink_name
            .as_deref()
            .is_some_and(|def| def == node_name)
            || devices.is_empty() && metadata.default_sink_name.is_none();

        let mut supported = alsa_info
            .map(|c| c.supported_formats.clone())
            .unwrap_or_default();
        if supported.is_empty() {
            supported = extract_pw_node_formats(props);
        }

        let pw_rate = extract_current_pw_rate(info, &metadata);
        let current_sample_rate_hz = alsa_info
            .map(|c| c.active_sample_rate_hz)
            .filter(|&r| r > 0)
            .or(if pw_rate > 0 { Some(pw_rate) } else { None })
            .unwrap_or_else(|| {
                if metadata.forced_rate_hz > 0 {
                    metadata.forced_rate_hz
                } else {
                    metadata.current_rate_hz
                }
            });

        let current_bit_depth = alsa_info
            .and_then(|c| c.active_bit_depth)
            .or_else(|| props.get("audio.format").and_then(Value::as_str).and_then(bit_depth_from_alsa_format))
            .or(Some(24));

        devices.push(AudioOutputDevice {
            id,
            name: display_name,
            transport,
            is_default,
            is_connected: true,
            current_sample_rate_hz,
            current_bit_depth,
            supported_formats: supported,
        });
    }

    // Recompute default cleanly if an explicit default matched a later node.
    if let Some(def) = metadata.default_sink_name.as_deref() {
        let target_id = format!("pw:{def}");
        if devices.iter().any(|d| d.id == target_id) {
            for d in &mut devices {
                d.is_default = d.id == target_id;
            }
        }
    }

    Ok(devices)
}

fn alsa_cards_to_devices(alsa_cards: &BTreeMap<u32, AlsaCardInfo>) -> Vec<AudioOutputDevice> {
    let mut list: Vec<AudioOutputDevice> = alsa_cards
        .values()
        .enumerate()
        .map(|(idx, card)| AudioOutputDevice {
            id: format!("alsa:hw:{}", card.card_index),
            name: card.short_name.clone(),
            transport: card.transport,
            is_default: card.is_playing || idx == 0,
            is_connected: true,
            current_sample_rate_hz: card.active_sample_rate_hz,
            current_bit_depth: card.active_bit_depth,
            supported_formats: card.supported_formats.clone(),
        })
        .collect();

    if list.iter().filter(|d| d.is_default).count() > 1 {
        let mut seen = false;
        for d in &mut list {
            if d.is_default {
                if seen {
                    d.is_default = false;
                } else {
                    seen = true;
                }
            }
        }
    }
    list
}

fn extract_metadata_from_values(items: &[Value]) -> PipeWireMetadata {
    let mut meta = PipeWireMetadata::default();
    for item in items {
        if item.get("type").and_then(Value::as_str) != Some("PipeWire:Interface:Metadata") {
            continue;
        }
        let meta_name = item
            .get("props")
            .and_then(|p| p.get("metadata.name"))
            .and_then(Value::as_str)
            .unwrap_or_default();

        let Some(entries) = item.get("metadata").and_then(Value::as_array) else {
            continue;
        };
        for entry in entries {
            let key = entry.get("key").and_then(Value::as_str).unwrap_or_default();
            let value = entry.get("value");
            match (meta_name, key) {
                ("default", "default.audio.sink") => {
                    if let Some(name) = value.and_then(|v| v.get("name")).and_then(Value::as_str) {
                        meta.default_sink_name = Some(name.to_string());
                    }
                }
                ("settings", "clock.rate") => {
                    if let Some(hz) = parse_u32_value(value) {
                        meta.current_rate_hz = hz;
                    }
                }
                ("settings", "clock.force-rate") => {
                    if let Some(hz) = parse_u32_value(value) {
                        meta.forced_rate_hz = hz;
                    }
                }
                ("settings", "clock.allowed-rates") => {
                    if let Some(arr) = value.and_then(Value::as_array) {
                        meta.allowed_rates_hz = arr
                            .iter()
                            .filter_map(|v| parse_u32_value(Some(v)))
                            .collect();
                    }
                }
                _ => {}
            }
        }
    }
    meta
}

fn parse_u32_value(val: Option<&Value>) -> Option<u32> {
    let v = val?;
    v.as_u64()
        .map(|n| n as u32)
        .or_else(|| v.as_str().and_then(|s| s.trim().parse::<u32>().ok()))
}

fn extract_pw_node_formats(props: &Value) -> Vec<SupportedFormat> {
    let mut rates: Vec<u32> = Vec::new();
    if let Some(arr) = props.get("audio.allowed-rates").and_then(Value::as_array) {
        for v in arr {
            if let Some(r) = parse_u32_value(Some(v)) {
                rates.push(r);
            }
        }
    } else if let Some(s) = props.get("audio.allowed-rates").and_then(Value::as_str) {
        for part in s.trim_matches(&['[', ']'][..]).split(|c: char| c == ',' || c.is_whitespace()) {
            if let Ok(r) = part.trim().parse::<u32>() {
                rates.push(r);
            }
        }
    }
    if rates.is_empty() {
        rates = vec![44100, 48000, 88200, 96000, 176400, 192000];
    }

    let mut out = Vec::new();
    for r in rates {
        out.push(SupportedFormat {
            sample_rate_hz: r,
            bit_depth: 24,
        });
        out.push(SupportedFormat {
            sample_rate_hz: r,
            bit_depth: 32,
        });
    }
    out
}

fn extract_current_pw_rate(info: &Value, metadata: &PipeWireMetadata) -> u32 {
    if let Some(formats) = info.get("params").and_then(|p| p.get("Format")).and_then(Value::as_array) {
        for fmt in formats {
            if let Some(rate) = fmt.get("rate").and_then(|r| parse_u32_value(Some(r))) {
                if rate > 0 {
                    return rate;
                }
            }
        }
    }
    if metadata.forced_rate_hz > 0 {
        metadata.forced_rate_hz
    } else {
        metadata.current_rate_hz
    }
}

fn run_pw_metadata_set(key: &str, value: &str) -> Result<(), String> {
    let output = Command::new("pw-metadata")
        .args(["-n", "settings", "0", key, value])
        .output()
        .map_err(|err| format!("Failed to invoke `pw-metadata`: {err}"))?;
    if output.status.success() {
        Ok(())
    } else {
        let stderr = String::from_utf8_lossy(&output.stderr);
        Err(format!("pw-metadata failed for `{key}={value}`: {}", stderr.trim()))
    }
}

fn run_command_stdout(cmd: &str, args: &[&str]) -> Result<String, String> {
    let output = Command::new(cmd)
        .args(args)
        .output()
        .map_err(|err| format!("Failed to execute `{cmd}`: {err}"))?;
    if output.status.success() {
        Ok(String::from_utf8_lossy(&output.stdout).into_owned())
    } else {
        let stderr = String::from_utf8_lossy(&output.stderr);
        Err(format!("`{cmd}` exited with {}: {}", output.status, stderr.trim()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::alsa_proc::parse_asound_cards_text;

    #[test]
    fn parses_pw_dump_sinks_with_default_and_usb_dac() {
        let pw_json = r#"[
          {
            "id": 31,
            "type": "PipeWire:Interface:Metadata",
            "props": { "metadata.name": "default" },
            "metadata": [
              { "subject": 0, "key": "default.audio.sink", "type": "Spa:String:JSON", "value": { "name": "alsa_output.usb-Cayin_RU3-00.analog-stereo" } }
            ]
          },
          {
            "id": 32,
            "type": "PipeWire:Interface:Metadata",
            "props": { "metadata.name": "settings" },
            "metadata": [
              { "subject": 0, "key": "clock.rate", "value": 48000 },
              { "subject": 0, "key": "clock.force-rate", "value": 96000 },
              { "subject": 0, "key": "clock.allowed-rates", "value": [44100, 48000, 88200, 96000, 176400, 192000] }
            ]
          },
          {
            "id": 50,
            "type": "PipeWire:Interface:Node",
            "info": {
              "state": "running",
              "props": {
                "media.class": "Audio/Sink",
                "node.name": "alsa_output.pci-0000_00_1f.3.analog-stereo",
                "node.description": "Built-in Audio Analog Stereo",
                "device.bus": "pci",
                "alsa.card": 0
              }
            }
          },
          {
            "id": 54,
            "type": "PipeWire:Interface:Node",
            "info": {
              "state": "running",
              "props": {
                "media.class": "Audio/Sink",
                "node.name": "alsa_output.usb-Cayin_RU3-00.analog-stereo",
                "node.description": "Cayin RU3 (U2) Analog Stereo",
                "device.bus": "usb",
                "alsa.card": 1
              },
              "params": {
                "Format": [ { "rate": 96000, "channels": 2 } ]
              }
            }
          }
        ]"#;

        let mut cards = parse_asound_cards_text(
            " 0 [PCH]: HDA-Intel - HDA Intel PCH\n 1 [RU3]: USB-Audio - Cayin RU3 (U2)\n",
        );
        if let Some(ru3) = cards.get_mut(&1) {
            ru3.supported_formats = vec![
                SupportedFormat { sample_rate_hz: 44100, bit_depth: 32 },
                SupportedFormat { sample_rate_hz: 96000, bit_depth: 32 },
                SupportedFormat { sample_rate_hz: 384000, bit_depth: 32 },
            ];
            ru3.active_sample_rate_hz = 96000;
            ru3.active_bit_depth = Some(32);
        }

        let devices = parse_pw_dump_outputs(pw_json, &cards).unwrap();
        assert_eq!(devices.len(), 2);
        let usb = devices.iter().find(|d| d.transport == TransportType::Usb).unwrap();
        assert!(usb.is_default);
        assert_eq!(usb.current_sample_rate_hz, 96_000);
        assert_eq!(usb.current_bit_depth, Some(32));
        assert!(usb.supported_formats.iter().any(|f| f.sample_rate_hz == 384_000));
        let builtin = devices.iter().find(|d| d.transport == TransportType::BuiltIn).unwrap();
        assert!(!builtin.is_default);
    }
}
