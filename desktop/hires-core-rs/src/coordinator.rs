use crate::models::{
    now_unix_ms, AppPreferences, AudioOutputDevice, DetectionMethod, ResolutionStrategy,
    SwitchHistoryItem, SwitchStatus, TrackAudioFormat,
};
use crate::rate_resolver::resolve_target;
use crate::state::StateStore;
use std::time::Instant;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ApplyResult {
    pub applied_rate_hz: u32,
    pub applied_bit_depth: Option<u16>,
}

/// Platform audio hardware abstraction implemented by `hires-windows` (WASAPI) and `hires-linux` (PipeWire/ALSA).
pub trait AudioBackend {
    fn list_output_devices(&mut self) -> Result<Vec<AudioOutputDevice>, String>;
    fn apply_format(
        &mut self,
        device_id: &str,
        sample_rate_hz: u32,
        bit_depth: Option<u16>,
    ) -> Result<ApplyResult, String>;
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AppSnapshot {
    pub latest_sample_rate_hz: u32,
    pub latest_bit_depth: Option<u16>,
    pub active_device: Option<AudioOutputDevice>,
    pub available_devices: Vec<AudioOutputDevice>,
    pub preferences: AppPreferences,
    pub last_strategy: Option<ResolutionStrategy>,
    pub recent_source_app: Option<String>,
    pub recent_track_title: Option<String>,
    pub last_error: Option<String>,
    pub recent_switches: Vec<SwitchHistoryItem>,
}

pub struct SwitchCoordinator<B: AudioBackend> {
    backend: B,
    store: StateStore,
    devices: Vec<AudioOutputDevice>,
    latest_detected_track: Option<TrackAudioFormat>,
    last_applied_source_app: Option<String>,
    last_applied_track_title: Option<String>,
    last_applied_signature: Option<String>,
    last_applied_rate_hz: u32,
    last_applied_bit_depth: Option<u16>,
    last_strategy: Option<ResolutionStrategy>,
    last_error: Option<String>,
}

impl<B: AudioBackend> SwitchCoordinator<B> {
    pub fn new(mut backend: B, store: StateStore) -> Self {
        let devices = backend.list_output_devices().unwrap_or_default();
        let active_rate = select_active_device(&devices, store.preferences().selected_device_id.as_deref())
            .map(|d| d.current_sample_rate_hz)
            .unwrap_or(0);
        let active_depth = select_active_device(&devices, store.preferences().selected_device_id.as_deref())
            .and_then(|d| d.current_bit_depth);

        Self {
            backend,
            store,
            devices,
            latest_detected_track: None,
            last_applied_source_app: None,
            last_applied_track_title: None,
            last_applied_signature: None,
            last_applied_rate_hz: active_rate,
            last_applied_bit_depth: active_depth,
            last_strategy: None,
            last_error: None,
        }
    }

    pub fn refresh_devices(&mut self) {
        match self.backend.list_output_devices() {
            Ok(list) => {
                self.devices = list;
                self.last_error = None;
            }
            Err(err) => {
                self.last_error = Some(err);
            }
        }
    }

    pub fn backend_mut(&mut self) -> &mut B {
        &mut self.backend
    }

    pub fn preferences(&self) -> &AppPreferences {
        self.store.preferences()
    }

    pub fn snapshot(&self) -> AppSnapshot {
        let active = self.active_device().cloned();
        let rate = if self.last_applied_rate_hz > 0 {
            self.last_applied_rate_hz
        } else {
            active.as_ref().map(|d| d.current_sample_rate_hz).unwrap_or(0)
        };
        let bit_depth = self
            .last_applied_bit_depth
            .or_else(|| active.as_ref().and_then(|d| d.current_bit_depth));

        AppSnapshot {
            latest_sample_rate_hz: rate,
            latest_bit_depth: bit_depth,
            active_device: active,
            available_devices: self.devices.clone(),
            preferences: self.store.preferences().clone(),
            last_strategy: self.last_strategy,
            recent_source_app: self.last_applied_source_app.clone(),
            recent_track_title: self.last_applied_track_title.clone(),
            last_error: self.last_error.clone(),
            recent_switches: self.store.history().iter().take(12).cloned().collect(),
        }
    }

    pub fn process_track(&mut self, track: TrackAudioFormat) {
        self.apply_track(track, false, false);
    }

    pub fn apply_manual_rate(&mut self, sample_rate_hz: u32, bit_depth: Option<u16>) {
        if sample_rate_hz == 0 {
            return;
        }
        let track = TrackAudioFormat {
            source_app: "Manual Override".to_string(),
            track_title: format!("Manual — {}", crate::models::format_khz(sample_rate_hz)),
            sample_rate_hz,
            bit_depth,
            detection_method: DetectionMethod::Manual,
        };
        self.apply_track(track, true, true);
    }

    pub fn toggle_paused(&mut self) {
        let mut prefs = self.store.preferences().clone();
        prefs.auto_switch_paused = !prefs.auto_switch_paused;
        let _ = self.store.set_preferences(prefs.clone());
        if !prefs.auto_switch_paused {
            if let Some(latest) = self.latest_detected_track.clone() {
                self.apply_track(latest, true, false);
            }
        }
    }

    pub fn set_max_sample_rate_ceiling(&mut self, cap_hz: Option<u32>) {
        let mut prefs = self.store.preferences().clone();
        prefs.max_sample_rate_hz = cap_hz;
        let _ = self.store.set_preferences(prefs.clone());
        if !prefs.auto_switch_paused {
            if let Some(latest) = self.latest_detected_track.clone() {
                self.apply_track(latest, true, false);
            }
        }
    }

    pub fn toggle_bit_depth_switching(&mut self) {
        let mut prefs = self.store.preferences().clone();
        prefs.bit_depth_switching_enabled = !prefs.bit_depth_switching_enabled;
        let _ = self.store.set_preferences(prefs.clone());
        if !prefs.auto_switch_paused {
            if let Some(latest) = self.latest_detected_track.clone() {
                self.apply_track(latest, true, false);
            }
        }
    }

    pub fn select_output_device(&mut self, device_id: Option<String>) {
        let mut prefs = self.store.preferences().clone();
        prefs.selected_device_id = device_id;
        let _ = self.store.set_preferences(prefs.clone());
        self.last_applied_signature = None;
        if !prefs.auto_switch_paused {
            if let Some(latest) = self.latest_detected_track.clone() {
                self.apply_track(latest, true, false);
            }
        }
    }

    fn apply_track(&mut self, track: TrackAudioFormat, force: bool, ignore_pause: bool) {
        if track.sample_rate_hz == 0 {
            return;
        }
        if track.detection_method != DetectionMethod::Manual {
            self.latest_detected_track = Some(track.clone());
        }
        if self.store.preferences().auto_switch_paused && !ignore_pause {
            return;
        }

        self.refresh_devices();
        let Some(target_device) = self.active_device().cloned() else {
            self.last_error = Some("No active output device detected".to_string());
            return;
        };

        let prefs = self.store.preferences().clone();
        let resolved = resolve_target(
            track.sample_rate_hz,
            track.bit_depth,
            &target_device,
            prefs.prefer_sample_rate_multiples,
            prefs.bit_depth_switching_enabled,
            prefs.max_sample_rate_hz,
        );

        let signature = format!(
            "{}|{}|{}",
            target_device.id,
            resolved.sample_rate_hz,
            resolved.bit_depth.map(|d| d as i32).unwrap_or(-1)
        );
        if !force
            && self.last_applied_signature.as_deref() == Some(signature.as_str())
            && target_device.current_sample_rate_hz == resolved.sample_rate_hz
        {
            return;
        }

        let started = Instant::now();
        let prev_rate = target_device.current_sample_rate_hz;
        match self.backend.apply_format(&target_device.id, resolved.sample_rate_hz, resolved.bit_depth) {
            Ok(result) => {
                let elapsed = started.elapsed().as_millis() as u64;
                self.last_applied_signature = Some(format!(
                    "{}|{}|{}",
                    target_device.id,
                    result.applied_rate_hz,
                    result.applied_bit_depth.map(|d| d as i32).unwrap_or(-1)
                ));
                self.last_applied_rate_hz = result.applied_rate_hz;
                self.last_applied_bit_depth = result.applied_bit_depth;
                self.last_strategy = Some(resolved.strategy);
                self.last_applied_source_app = Some(track.source_app.clone());
                self.last_applied_track_title = Some(track.track_title.clone());
                self.last_error = None;
                self.refresh_devices();

                let _ = self.store.push_history(SwitchHistoryItem {
                    timestamp_unix_ms: now_unix_ms(),
                    source_app: track.source_app,
                    track_title: track.track_title,
                    device_name: target_device.name,
                    previous_rate_hz: prev_rate,
                    requested_rate_hz: track.sample_rate_hz,
                    applied_rate_hz: result.applied_rate_hz,
                    applied_bit_depth: result.applied_bit_depth,
                    strategy: resolved.strategy,
                    status: SwitchStatus::Applied,
                    duration_ms: elapsed,
                    error_message: None,
                });
            }
            Err(err) => {
                let elapsed = started.elapsed().as_millis() as u64;
                self.last_error = Some(err.clone());
                let _ = self.store.push_history(SwitchHistoryItem {
                    timestamp_unix_ms: now_unix_ms(),
                    source_app: track.source_app,
                    track_title: track.track_title,
                    device_name: target_device.name,
                    previous_rate_hz: prev_rate,
                    requested_rate_hz: track.sample_rate_hz,
                    applied_rate_hz: prev_rate,
                    applied_bit_depth: None,
                    strategy: resolved.strategy,
                    status: SwitchStatus::Failed,
                    duration_ms: elapsed,
                    error_message: Some(err),
                });
            }
        }
    }

    fn active_device(&self) -> Option<&AudioOutputDevice> {
        select_active_device(&self.devices, self.store.preferences().selected_device_id.as_deref())
    }
}

fn select_active_device<'a>(devices: &'a [AudioOutputDevice], pinned_id: Option<&str>) -> Option<&'a AudioOutputDevice> {
    if let Some(id) = pinned_id {
        if let Some(matched) = devices.iter().find(|d| d.id == id && d.is_connected) {
            return Some(matched);
        }
    }
    devices
        .iter()
        .find(|d| d.is_default && d.is_connected)
        .or_else(|| devices.iter().find(|d| d.is_connected))
}
