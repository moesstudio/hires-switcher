mod hints;
#[cfg(windows)]
mod smtc;
#[cfg(windows)]
mod startup;
#[cfg(windows)]
mod tray;
#[cfg(windows)]
mod wasapi;

use clap::{Parser, Subcommand};
use hires_core_rs::audio_file::inspect_audio_file;
#[cfg(not(windows))]
use hires_core_rs::coordinator::{ApplyResult, AudioBackend};
use hires_core_rs::coordinator::SwitchCoordinator;
#[cfg(not(windows))]
use hires_core_rs::models::AudioOutputDevice;
use hires_core_rs::models::{format_khz, DetectionMethod, TrackAudioFormat};
use hires_core_rs::state::StateStore;
use std::env;
use std::path::PathBuf;

#[derive(Parser)]
#[command(
    name = "hires-switcher",
    version,
    about = "Automatic WASAPI sample rate switcher & Windows system tray app"
)]
struct Cli {
    #[arg(long, global = true, help = "Custom JSON state file path")]
    state_path: Option<PathBuf>,

    #[arg(long, help = "Launch the Windows system tray experience")]
    tray: bool,

    #[command(subcommand)]
    command: Option<Commands>,
}

#[derive(Subcommand)]
enum Commands {
    /// Start the Windows system tray icon and SMTC automatic switcher
    Tray,
    /// Show active DAC, WASAPI sample rate, ceiling, and pause status
    Status {
        #[arg(long)]
        json: bool,
    },
    /// List active WASAPI output endpoints and supported Shared Mode formats
    Devices {
        #[arg(long)]
        json: bool,
    },
    /// Switch WASAPI Shared Mode sample rate manually (or inspect a local file with --from-file)
    ApplyRate {
        hz: Option<u32>,
        #[arg(long)]
        bit_depth: Option<u16>,
        #[arg(long)]
        from_file: Option<PathBuf>,
    },
    /// Select target output endpoint ID (`auto` uses Windows default endpoint)
    SelectDevice { device_id: String },
    /// Pause automatic sample rate switching
    Pause,
    /// Resume automatic sample rate switching
    Resume,
    /// Set maximum sample rate ceiling in Hz (`off` removes ceiling)
    SetCap { value: String },
    /// Show recent sample rate switches
    History {
        #[arg(long, default_value_t = 12)]
        limit: usize,
        #[arg(long)]
        json: bool,
    },
    /// Register HiRes Switcher to start automatically on Windows login
    InstallStartup,
    /// Remove HiRes Switcher from Windows login startup
    UninstallStartup,
}

#[cfg(not(windows))]
struct StubBackend;

#[cfg(not(windows))]
impl AudioBackend for StubBackend {
    fn list_output_devices(&mut self) -> Result<Vec<AudioOutputDevice>, String> {
        Err("WASAPI audio backend is only available on Windows".to_string())
    }

    fn apply_format(
        &mut self,
        _device_id: &str,
        _sample_rate_hz: u32,
        _bit_depth: Option<u16>,
    ) -> Result<ApplyResult, String> {
        Err("WASAPI audio backend is only available on Windows".to_string())
    }
}

#[cfg(windows)]
type PlatformBackend = wasapi::WasapiBackend;
#[cfg(not(windows))]
type PlatformBackend = StubBackend;

fn default_state_path() -> PathBuf {
    if let Ok(local) = env::var("LOCALAPPDATA") {
        if !local.trim().is_empty() {
            return PathBuf::from(local).join("HiResSwitcher\\state.json");
        }
    }
    if let Ok(home) = env::var("HOME") {
        if !home.trim().is_empty() {
            return PathBuf::from(home).join(".config/hires-switcher/state.json");
        }
    }
    PathBuf::from("hires-switcher-win-state.json")
}

fn load_coordinator(state_path: Option<PathBuf>) -> Result<SwitchCoordinator<PlatformBackend>, String> {
    let path = state_path.unwrap_or_else(default_state_path);
    let store = StateStore::open(&path)
        .map_err(|err| format!("Failed opening state at {}: {err}", path.display()))?;
    #[cfg(windows)]
    let backend = wasapi::WasapiBackend::default();
    #[cfg(not(windows))]
    let backend = StubBackend;
    Ok(SwitchCoordinator::new(backend, store))
}

fn main() {
    let cli = Cli::parse();
    let default_cmd = if cfg!(windows) || cli.tray {
        Commands::Tray
    } else {
        Commands::Status { json: false }
    };

    let result = match cli.command.unwrap_or(default_cmd) {
        Commands::Tray => cmd_tray(cli.state_path),
        Commands::Status { json } => cmd_status(cli.state_path, json),
        Commands::Devices { json } => cmd_devices(cli.state_path, json),
        Commands::ApplyRate {
            hz,
            bit_depth,
            from_file,
        } => cmd_apply_rate(cli.state_path, hz, bit_depth, from_file),
        Commands::SelectDevice { device_id } => cmd_select_device(cli.state_path, &device_id),
        Commands::Pause => cmd_set_paused(cli.state_path, true),
        Commands::Resume => cmd_set_paused(cli.state_path, false),
        Commands::SetCap { value } => cmd_set_cap(cli.state_path, &value),
        Commands::History { limit, json } => cmd_history(cli.state_path, limit, json),
        Commands::InstallStartup => cmd_install_startup(true),
        Commands::UninstallStartup => cmd_install_startup(false),
    };

    if let Err(err) = result {
        eprintln!("Error: {err}");
        std::process::exit(1);
    }
}

fn cmd_tray(state_path: Option<PathBuf>) -> Result<(), String> {
    #[cfg(windows)]
    {
        let coordinator = load_coordinator(state_path)?;
        tray::run_tray(coordinator)
    }
    #[cfg(not(windows))]
    {
        let _ = state_path;
        Err("Windows tray mode requires a Windows host".to_string())
    }
}

fn cmd_install_startup(enable: bool) -> Result<(), String> {
    #[cfg(windows)]
    {
        startup::set_startup_enabled(enable)?;
        println!(
            "Windows startup entry {}",
            if enable { "installed" } else { "removed" }
        );
        Ok(())
    }
    #[cfg(not(windows))]
    {
        let _ = enable;
        Err("Windows startup registry management requires a Windows host".to_string())
    }
}

fn cmd_status(state_path: Option<PathBuf>, as_json: bool) -> Result<(), String> {
    let mut coordinator = load_coordinator(state_path)?;
    coordinator.refresh_devices();
    let snap = coordinator.snapshot();

    if as_json {
        let payload = serde_json::json!({
            "latest_sample_rate_hz": snap.latest_sample_rate_hz,
            "latest_bit_depth": snap.latest_bit_depth,
            "active_device": snap.active_device,
            "preferences": snap.preferences,
            "last_error": snap.last_error,
        });
        println!("{}", serde_json::to_string_pretty(&payload).unwrap_or_default());
        return Ok(());
    }

    println!("HiRes Switcher (Windows)");
    if let Some(dev) = snap.active_device {
        println!("Device  : {} [{}]", dev.name, dev.transport.badge_label());
        println!("DeviceID: {}", dev.id);
    } else {
        println!("Device  : None");
    }
    println!(
        "Rate    : {} {}",
        format_khz(snap.latest_sample_rate_hz),
        snap.latest_bit_depth.map(|b| format!("{b}-bit")).unwrap_or_default()
    );
    if let Some(err) = snap.last_error {
        println!("Warning : {err}");
    }
    Ok(())
}

fn cmd_devices(state_path: Option<PathBuf>, as_json: bool) -> Result<(), String> {
    let mut coordinator = load_coordinator(state_path)?;
    coordinator.refresh_devices();
    let snap = coordinator.snapshot();
    if as_json {
        println!(
            "{}",
            serde_json::to_string_pretty(&snap.available_devices).unwrap_or_default()
        );
        return Ok(());
    }
    if snap.available_devices.is_empty() {
        println!("No active WASAPI endpoints found.");
        return Ok(());
    }
    for dev in snap.available_devices {
        println!(
            "{} [{}] ({})  id={}",
            dev.name,
            dev.transport.badge_label(),
            format_khz(dev.current_sample_rate_hz),
            dev.id
        );
    }
    Ok(())
}

fn cmd_apply_rate(
    state_path: Option<PathBuf>,
    hz: Option<u32>,
    bit_depth: Option<u16>,
    from_file: Option<PathBuf>,
) -> Result<(), String> {
    let mut coordinator = load_coordinator(state_path)?;
    if let Some(file) = from_file {
        let probed = inspect_audio_file(&file)
            .ok_or_else(|| format!("Unsupported audio file header: {}", file.display()))?;
        coordinator.process_track(TrackAudioFormat {
            source_app: "Local File CLI".to_string(),
            track_title: file
                .file_name()
                .map(|n| n.to_string_lossy().into_owned())
                .unwrap_or_else(|| "Local Track".to_string()),
            sample_rate_hz: probed.sample_rate_hz,
            bit_depth: bit_depth.or(probed.bit_depth),
            detection_method: DetectionMethod::LocalFileHeader,
        });
    } else if let Some(rate_hz) = hz {
        coordinator.apply_manual_rate(rate_hz, bit_depth);
    } else {
        return Err("Provide <HZ> or --from-file <PATH>".to_string());
    }

    let snap = coordinator.snapshot();
    if let Some(err) = snap.last_error {
        return Err(err);
    }
    println!(
        "Applied {} {} on {}",
        format_khz(snap.latest_sample_rate_hz),
        snap.latest_bit_depth.map(|b| format!("{b}-bit")).unwrap_or_default(),
        snap.active_device
            .map(|d| d.name)
            .unwrap_or_else(|| "Default Device".to_string())
    );
    Ok(())
}

fn cmd_select_device(state_path: Option<PathBuf>, device_id: &str) -> Result<(), String> {
    let mut coordinator = load_coordinator(state_path)?;
    let target = if device_id.eq_ignore_ascii_case("auto") {
        None
    } else {
        Some(device_id.to_string())
    };
    coordinator.select_output_device(target);
    println!("Updated selected Windows output device");
    Ok(())
}

fn cmd_set_paused(state_path: Option<PathBuf>, paused: bool) -> Result<(), String> {
    let mut coordinator = load_coordinator(state_path)?;
    if coordinator.preferences().auto_switch_paused != paused {
        coordinator.toggle_paused();
    }
    println!("Auto-switching {}", if paused { "paused" } else { "resumed" });
    Ok(())
}

fn cmd_set_cap(state_path: Option<PathBuf>, value: &str) -> Result<(), String> {
    let mut coordinator = load_coordinator(state_path)?;
    let cap = if value.eq_ignore_ascii_case("off") || value.eq_ignore_ascii_case("unlimited") {
        None
    } else {
        Some(
            value
                .parse::<u32>()
                .map_err(|_| format!("Invalid ceiling `{value}`"))?,
        )
    };
    coordinator.set_max_sample_rate_ceiling(cap);
    println!(
        "Ceiling set to {}",
        cap.map(format_khz).unwrap_or_else(|| "Unlimited".to_string())
    );
    Ok(())
}

fn cmd_history(state_path: Option<PathBuf>, limit: usize, as_json: bool) -> Result<(), String> {
    let coordinator = load_coordinator(state_path)?;
    let items: Vec<_> = coordinator
        .snapshot()
        .recent_switches
        .into_iter()
        .take(limit)
        .collect();
    if as_json {
        println!("{}", serde_json::to_string_pretty(&items).unwrap_or_default());
        return Ok(());
    }
    if items.is_empty() {
        println!("No switches recorded yet.");
        return Ok(());
    }
    for item in items {
        println!(
            "{} -> {} [{}] ({})",
            format_khz(item.previous_rate_hz),
            format_khz(item.applied_rate_hz),
            item.source_app,
            item.track_title
        );
    }
    Ok(())
}
