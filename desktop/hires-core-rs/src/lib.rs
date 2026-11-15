pub mod audio_file;
pub mod coordinator;
pub mod models;
pub mod rate_resolver;
pub mod state;

#[cfg(test)]
mod tests {
    use super::audio_file::inspect_audio_bytes;
    use super::coordinator::{ApplyResult, AudioBackend, SwitchCoordinator};
    use super::models::*;
    use super::rate_resolver::resolve_target;
    use super::state::StateStore;
    use tempfile::tempdir;

    fn sample_dac() -> AudioOutputDevice {
        let rates = [44_100, 48_000, 88_200, 96_000, 176_400, 192_000];
        let mut formats = Vec::new();
        for rate in rates {
            for depth in [16, 24] {
                formats.push(SupportedFormat {
                    sample_rate_hz: rate,
                    bit_depth: depth,
                });
            }
        }
        AudioOutputDevice {
            id: "usb-dac-1".to_string(),
            name: "Cayin RU3 (U2)".to_string(),
            transport: TransportType::Usb,
            is_default: true,
            is_connected: true,
            current_sample_rate_hz: 44_100,
            current_bit_depth: Some(16),
            supported_formats: formats,
        }
    }

    struct MockBackend {
        devices: Vec<AudioOutputDevice>,
        calls: Vec<(String, u32, Option<u16>)>,
    }

    impl AudioBackend for MockBackend {
        fn list_output_devices(&mut self) -> Result<Vec<AudioOutputDevice>, String> {
            Ok(self.devices.clone())
        }

        fn apply_format(
            &mut self,
            device_id: &str,
            sample_rate_hz: u32,
            bit_depth: Option<u16>,
        ) -> Result<ApplyResult, String> {
            self.calls.push((device_id.to_string(), sample_rate_hz, bit_depth));
            if let Some(dev) = self.devices.iter_mut().find(|d| d.id == device_id) {
                dev.current_sample_rate_hz = sample_rate_hz;
                dev.current_bit_depth = bit_depth.or(dev.current_bit_depth);
            }
            Ok(ApplyResult {
                applied_rate_hz: sample_rate_hz,
                applied_bit_depth: bit_depth,
            })
        }
    }

    #[test]
    fn rate_resolver_respects_ceiling_and_clock_families() {
        let dac = sample_dac();
        let resolved_48_family = resolve_target(192_000, Some(24), &dac, true, true, Some(96_000));
        assert_eq!(resolved_48_family.sample_rate_hz, 96_000);
        assert_eq!(resolved_48_family.bit_depth, Some(24));
        assert_eq!(resolved_48_family.strategy, ResolutionStrategy::IntegerMultiple);

        let resolved_441_family = resolve_target(176_400, Some(24), &dac, true, true, Some(96_000));
        assert_eq!(resolved_441_family.sample_rate_hz, 88_200);
        assert_eq!(resolved_441_family.strategy, ResolutionStrategy::IntegerMultiple);
    }

    #[test]
    fn inspects_synthetic_flac_and_wav_headers() {
        // Synthetic FLAC STREAMINFO: 96000 Hz, 2 ch, 24-bit
        // raw = (96000 << 12) | (1 << 9) | (23 << 4)
        let mut flac = vec![0u8; 42];
        flac[0..4].copy_from_slice(b"fLaC");
        flac[4] = 0x80; // last metadata block, type 0 (STREAMINFO)
        flac[5..8].copy_from_slice(&[0, 0, 34]);
        let raw: u32 = (96_000 << 12) | (1 << 9) | (23 << 4);
        flac[18..22].copy_from_slice(&raw.to_be_bytes());

        let parsed_flac = inspect_audio_bytes(&flac).expect("FLAC STREAMINFO should parse");
        assert_eq!(parsed_flac.sample_rate_hz, 96_000);
        assert_eq!(parsed_flac.bit_depth, Some(24));

        // Synthetic WAV header: 192000 Hz, 24-bit
        let mut wav = vec![0u8; 44];
        wav[0..4].copy_from_slice(b"RIFF");
        wav[8..12].copy_from_slice(b"WAVE");
        wav[12..16].copy_from_slice(b"fmt ");
        wav[16..20].copy_from_slice(&16u32.to_le_bytes());
        wav[24..28].copy_from_slice(&192_000u32.to_le_bytes());
        wav[34..36].copy_from_slice(&24u16.to_le_bytes());

        let parsed_wav = inspect_audio_bytes(&wav).expect("WAV fmt chunk should parse");
        assert_eq!(parsed_wav.sample_rate_hz, 192_000);
        assert_eq!(parsed_wav.bit_depth, Some(24));
    }

    #[test]
    fn coordinator_handles_ceiling_pause_manual_override_and_persistence() {
        let dir = tempdir().unwrap();
        let state_path = dir.path().join("state.json");
        let store = StateStore::open(&state_path).unwrap();
        let backend = MockBackend {
            devices: vec![sample_dac()],
            calls: Vec::new(),
        };
        let mut coord = SwitchCoordinator::new(backend, store);

        // Apply 96k FLAC track
        coord.process_track(TrackAudioFormat {
            source_app: "Foobar".into(),
            track_title: "Clairo - Sofia.flac".into(),
            sample_rate_hz: 96_000,
            bit_depth: Some(24),
            detection_method: DetectionMethod::LocalFileHeader,
        });
        assert_eq!(coord.snapshot().latest_sample_rate_hz, 96_000);

        // Pause -> ignores auto track
        coord.toggle_paused();
        coord.process_track(TrackAudioFormat {
            source_app: "Foobar".into(),
            track_title: "Alicia.flac".into(),
            sample_rate_hz: 44_100,
            bit_depth: Some(16),
            detection_method: DetectionMethod::LocalFileHeader,
        });
        assert_eq!(coord.snapshot().latest_sample_rate_hz, 96_000);

        // Manual override still works while paused
        coord.apply_manual_rate(192_000, Some(24));
        assert_eq!(coord.snapshot().latest_sample_rate_hz, 192_000);
        assert_eq!(
            coord.snapshot().recent_switches.first().map(|h| h.source_app.as_str()),
            Some("Manual Override")
        );

        // Resuming auto-switch applies latest detected track (44.1 kHz)
        coord.toggle_paused();
        assert_eq!(coord.snapshot().latest_sample_rate_hz, 44_100);

        // Re-opening store preserves preferences & history
        drop(coord);
        let reopened = StateStore::open(&state_path).unwrap();
        assert!(!reopened.preferences().auto_switch_paused);
        assert!(reopened.history().len() >= 3);
    }
}
