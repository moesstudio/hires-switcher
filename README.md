# HiRes Switcher

Automatic, bit-accurate DAC sample rate switcher across **macOS**, **Windows**, and **Linux** inside a single monorepo.

Keep your USB DAC, studio monitor interface, or headphone amplifier locked to each track's native sample rate without manual OS mixer juggling or unwanted resampling.

## Platform Support Matrix

| Platform | Engine / Target | Track Detection | Audio Switching Mechanism | UI Mode |
| --- | --- | --- | --- | --- |
| **macOS 15+ (Apple Silicon `arm64` & Intel `x86_64`)** | Native Swift (`Sources/`) | CoreAudio `kAudioDevicePropertyNominalSampleRate`, unified playback log watchers, Apple Music / Spotify / local FLAC/WAV/AIFF header probing | CoreAudio HAL (`AudioObjectSetPropertyData`) + bit depth matching | Native SwiftUI Menu Bar Extra (`HiRes Switcher.app`) |
| **Windows 10/11** | Rust (`desktop/hires-windows`) | Windows SMTC (`GlobalSystemMediaTransportControlsSessionManager`) + title/header parsing | WASAPI COM (`IMMDeviceEnumerator`, `IAudioClient::IsFormatSupported`, `IPolicyConfig::SetDeviceFormat`) + HKCU Run startup | Native Windows System Tray (`tray-icon` + `muda`) + CLI |
| **Linux** | Rust (`desktop/hires-linux`) | Event-driven MPRIS D-Bus (`dbus-monitor`) + `file://` FLAC/WAV/AIFF header inspector | PipeWire (`pw-metadata clock.force-rate` & `pw-dump`) + ALSA `/proc/asound` (`stream*`, `hw_params`) + `systemd --user` service | Background Daemon + CLI |

## Key Features

- **Integer Multiple & Ceiling Controls:** Respect your DAC's hardware limits cleanly (e.g., cap at `192.0 kHz` or `384.0 kHz`) and resolve unsupported intermediate rates via exact match or clean integer multiples (`2x` / `4x`).
- **Local File Header Inspection:** Reads `fLaC` STREAMINFO, `RIFF/WAVE` `fmt`, and `FORM/AIFF` `COMM` binary headers directly to verify true source sample rate and bit depth.
- **Pause & Manual Override:** Temporarily pause automatic tracking or manually force a fixed hardware rate (`44.1 kHz` – `768.0 kHz`) at any time.
- **Persistent Switch History:** Records recent sample rate transitions, source apps, active DACs, and resolution strategies locally.

## Monorepo Layout

- `Package.swift`, `Sources/`, `Tests/` — macOS SwiftUI Menu Bar app & CoreAudio/SQLite core engine.
- `scripts/` — macOS packaging, signing, and notarization scripts.
- `site/` — Product landing site assets.
- `desktop/hires-core-rs/` — Cross-platform Rust domain logic, integer-multiple resolver, FLAC/WAV/AIFF header parser, and state persistence shared by Windows and Linux.
- `desktop/hires-windows/` — Windows WASAPI backend, SMTC watcher, Registry startup integration, System Tray UI, and CLI.
- `desktop/hires-linux/` — Linux PipeWire/ALSA procfs backend, event-driven MPRIS D-Bus listener, `systemd --user` service installer, and CLI.
- `.github/workflows/release.yml` — Automated multi-OS CI build & GitHub Release pipeline for macOS, Windows, and Linux.

## Building from Source

### macOS

```bash
swift test
./scripts/package-app.sh          # builds both Apple Silicon (arm64) and Intel (x86_64)
```

Outputs separate `.app` bundles (`dist/arm64/HiRes Switcher.app`, `dist/x86_64/HiRes Switcher.app`) along with `.dmg` and `.zip` archives for each architecture. To build a single architecture, pass `arm64` or `x86_64`:

```bash
./scripts/package-app.sh arm64
./scripts/package-app.sh x86_64
```

### Windows (PowerShell / MSVC)

```powershell
cd desktop
cargo test --workspace
cargo build --release -p hires-windows
.\target\release\hires-switcher-win.exe --tray
```

### Linux (PipeWire + D-Bus + ALSA)

```bash
cd desktop
cargo test --workspace
cargo build --release -p hires-linux
./target/release/hires-switcher status
./target/release/hires-switcher install-service
```

## Releases

Prebuilt macOS, Windows, and Linux binaries are published via GitHub Actions on every version tag (`v*`):
`https://github.com/moesstudio/hires-switcher/releases`

Tagging a version (`git tag v1.0.0 && git push --tags`) triggers `.github/workflows/release.yml` across `macos-15`, `windows-latest`, and `ubuntu-latest` to attach ready-to-run artifacts and SHA-256 checksums to GitHub Releases.

## License & Copyright

Released under the [MIT License](LICENSE) — Copyright © 2026 Ujang Mustamar.
