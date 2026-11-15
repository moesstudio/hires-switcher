#![cfg(windows)]

use crate::hints::{friendly_source_name, resolve_track_from_metadata};
use hires_core_rs::models::TrackAudioFormat;
use windows::Media::Control::{
    GlobalSystemMediaTransportControlsSessionManager,
    GlobalSystemMediaTransportControlsSessionPlaybackStatus,
};

/// Queries the currently active Windows SMTC media session and extracts audio format hints when playing.
pub fn poll_active_smtc_track() -> Option<TrackAudioFormat> {
    let op = GlobalSystemMediaTransportControlsSessionManager::RequestAsync().ok()?;
    let manager = op.join().ok()?;
    let session = manager.GetCurrentSession().ok()?;

    let playback_info = session.GetPlaybackInfo().ok()?;
    let status = playback_info.PlaybackStatus().ok()?;
    if status != GlobalSystemMediaTransportControlsSessionPlaybackStatus::Playing {
        return None;
    }

    let source_app = session
        .SourceAppUserModelId()
        .ok()
        .map(|s| friendly_source_name(&s.to_string_lossy()))
        .unwrap_or_else(|| "Windows Media".to_string());

    let props = session.TryGetMediaPropertiesAsync().ok()?.join().ok()?;
    let title = props.Title().map(|s| s.to_string_lossy()).unwrap_or_default();
    let artist = props.Artist().map(|s| s.to_string_lossy()).unwrap_or_default();
    let subtitle = props
        .Subtitle()
        .map(|s| s.to_string_lossy())
        .unwrap_or_default();

    resolve_track_from_metadata(&source_app, &title, &artist, &subtitle, None)
}
