use serde::{Deserialize, Serialize};
use std::time::{SystemTime, UNIX_EPOCH};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TransportType {
    Usb,
    BuiltIn,
    Bluetooth,
    HdmiDisplayPort,
    Aggregate,
    Virtual,
    Unknown,
}

impl TransportType {
    pub fn badge_label(self) -> &'static str {
        match self {
            Self::Usb => "USB",
            Self::BuiltIn => "Built-in",
            Self::Bluetooth => "BT",
            Self::HdmiDisplayPort => "HDMI",
            Self::Aggregate => "Aggr",
            Self::Virtual => "Virtual",
            Self::Unknown => "Audio",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ResolutionStrategy {
    Exact,
    IntegerMultiple,
    NearestHigher,
    NearestAvailable,
    Unchanged,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DetectionMethod {
    LocalFileHeader,
    MediaSession,
    OsAudioLog,
    PipeWire,
    Manual,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SwitchStatus {
    Applied,
    Skipped,
    Failed,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SupportedFormat {
    pub sample_rate_hz: u32,
    pub bit_depth: u16,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AudioOutputDevice {
    pub id: String,
    pub name: String,
    pub transport: TransportType,
    pub is_default: bool,
    pub is_connected: bool,
    pub current_sample_rate_hz: u32,
    pub current_bit_depth: Option<u16>,
    pub supported_formats: Vec<SupportedFormat>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TrackAudioFormat {
    pub source_app: String,
    pub track_title: String,
    pub sample_rate_hz: u32,
    pub bit_depth: Option<u16>,
    pub detection_method: DetectionMethod,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AppPreferences {
    pub bit_depth_switching_enabled: bool,
    pub prefer_sample_rate_multiples: bool,
    pub launch_at_login: bool,
    pub selected_device_id: Option<String>,
    pub auto_switch_paused: bool,
    pub max_sample_rate_hz: Option<u32>,
    pub multi_player_detection_enabled: bool,
}

impl Default for AppPreferences {
    fn default() -> Self {
        Self {
            bit_depth_switching_enabled: true,
            prefer_sample_rate_multiples: true,
            launch_at_login: false,
            selected_device_id: None,
            auto_switch_paused: false,
            max_sample_rate_hz: None,
            multi_player_detection_enabled: true,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SwitchHistoryItem {
    pub timestamp_unix_ms: u64,
    pub source_app: String,
    pub track_title: String,
    pub device_name: String,
    pub previous_rate_hz: u32,
    pub requested_rate_hz: u32,
    pub applied_rate_hz: u32,
    pub applied_bit_depth: Option<u16>,
    pub strategy: ResolutionStrategy,
    pub status: SwitchStatus,
    pub duration_ms: u64,
    pub error_message: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ResolvedAudioTarget {
    pub sample_rate_hz: u32,
    pub bit_depth: Option<u16>,
    pub strategy: ResolutionStrategy,
}

pub fn format_khz(hz: u32) -> String {
    if hz == 0 {
        return "-- kHz".to_string();
    }
    format!("{:.1} kHz", f64::from(hz) / 1000.0)
}

pub fn now_unix_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}
