mod alsa_proc;
mod mpris;
mod pipewire;

use crate::pipewire::LinuxAudioBackend;
use clap::{Parser, Subcommand};
use hires_core_rs::audio_file::inspect_audio_file;
use hires_core_rs::coordinator::SwitchCoordinator;
use hires_core_rs::models::{format_khz, DetectionMethod, TrackAudioFormat};
use hires_core_rs::state::StateStore;
use std::env;
use std::fs;
use std::path::PathBuf;
use std::process::Command;

#[derive(Parser)]
#[command(
    name = "hires-switcher",
    version,
    about = "Automatic bit-accurate sample rate switching for Linux (PipeWire + ALSA + MPRIS)"
)]
struct Cli {
    #[arg(long, global = true, help = "Custom JSON state file path")]
    state_path: Option<PathBuf>,

    #[command(subcommand)]
    command: Option<Commands>,
}

#[derive(Subcommand)]
enum Commands {
    /// Run the event-driven MPRIS + PipeWire automatic sample rate daemon
    Run,
    /// Show current active DAC, sample rate, ceiling, and pause status
    Status {
        #[arg(long)]
        json: bool,
    },
    /// List PipeWire / ALSA output devices and supported hardware formats
    Devices {
        #[arg(long)]
        json: bool,
    },
    /// Manually lock PipeWire clock.force-rate to the given Hz (or pass a local file path via --from-file)
    ApplyRate {
        hz: Option<u32>,
        #[arg(long)]
        bit_depth: Option<u16>,
        #[arg(long)]
        from_file: Option<PathBuf>,
    },
    /// Reset PipeWire clock.force-rate back to dynamic/auto (0)
    ResetRate,
    /// Select target output device ID (`auto` clears pinned device)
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
    /// Install & enable systemd --user background service
    InstallService {
        #[arg(long)]
        dry_run: bool,
    },
    /// Disable & remove systemd --user background service
    UninstallService,
}

fn default_state_path() -> PathBuf {
    if let Ok(xdg) = env::var("XDG_STATE_HOME") {
        if !xdg.trim().is_empty() {
            return PathBuf::from(xdg).join("hires-switcher/state.json");
        }
    }
    if let Ok(home) = env::var("HOME") {
        if !home.trim().is_empty() {
            return PathBuf::from(home).join(".local/state/hires-switcher/state.json");
        }
    }
    PathBuf::from("hires-switcher-state.json")
}

fn load_coordinator(state_path: Option<PathBuf>) -> Result<SwitchCoordinator<LinuxAudioBackend>, String> {
    let path = state_path.unwrap_or_else(default_state_path);
    let store = StateStore::open(&path)
        .map_err(|err| format!("Failed to open state at {}: {err}", path.display()))?;
    Ok(SwitchCoordinator::new(LinuxAudioBackend::default(), store))
}

fn main() {
    let cli = Cli::parse();
    let result = match cli.command.unwrap_or(Commands::Status { json: false }) {
        Commands::Run => run_daemon(cli.state_path),
        Commands::Status { json } => cmd_status(cli.state_path, json),
        Commands::Devices { json } => cmd_devices(cli.state_path, json),
        Commands::ApplyRate {
            hz,
            bit_depth,
            from_file,
        } => cmd_apply_rate(cli.state_path, hz, bit_depth, from_file),
        Commands::ResetRate => cmd_reset_rate(cli.state_path),
        Commands::SelectDevice { device_id } => cmd_select_device(cli.state_path, &device_id),
        Commands::Pause => cmd_set_paused(cli.state_path, true),
        Commands::Resume => cmd_set_paused(cli.state_path, false),
        Commands::SetCap { value } => cmd_set_cap(cli.state_path, &value),
        Commands::History { limit, json } => cmd_history(cli.state_path, limit, json),
        Commands::InstallService { dry_run } => cmd_install_service(dry_run),
        Commands::UninstallService => cmd_uninstall_service(),
    };

    if let Err(err) = result {
        eprintln!("Error: {err}");
        std::process::exit(1);
    }
}

fn run_daemon(state_path: Option<PathBuf>) -> Result<(), String> {
    let mut coordinator = load_coordinator(state_path)?;
    let snap = coordinator.snapshot();
    if let Some(dev) = &snap.active_device {
        println!(
            "HiRes Switcher Linux daemon active on {} ({})",
            dev.name,
            format_khz(dev.current_sample_rate_hz)
        );
    } else {
        println!("HiRes Switcher Linux daemon active (awaiting PipeWire sink & MPRIS track events)");
    }

    mpris::listen_mpris_forever(|event| {
        if let Some(track) = event.to_track_format() {
            coordinator.process_track(track);
            let s = coordinator.snapshot();
            if let Some(err) = &s.last_error {
                eprintln!("[switch error] {err}");
            } else {
                println!(
                    "[switch] {} -> {} ({})",
                    s.recent_source_app.as_deref().unwrap_or("Player"),
                    format_khz(s.latest_sample_rate_hz),
                    s.active_device.as_ref().map(|d| d.name.as_str()).unwrap_or("No DAC")
                );
            }
        }
    })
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

    println!("HiRes Switcher (Linux)");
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
    if let Ok(pw_meta) = coordinator.backend_mut().current_clock_metadata() {
        if pw_meta.forced_rate_hz > 0 {
            println!("PipeWire: clock.force-rate = {} Hz", pw_meta.forced_rate_hz);
        }
    }
    println!(
        "Mode    : {}",
        if snap.preferences.auto_switch_paused { "Paused" } else { "Auto-Switching" }
    );
    println!(
        "Ceiling : {}",
        snap.preferences
            .max_sample_rate_hz
            .map(format_khz)
            .unwrap_or_else(|| "Unlimited".to_string())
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
        println!("No PipeWire or ALSA output devices found.");
        return Ok(());
    }

    for dev in snap.available_devices {
        let marker = if snap
            .active_device
            .as_ref()
            .is_some_and(|a| a.id == dev.id)
        {
            "*"
        } else {
            " "
        };
        println!(
            "{marker} {} [{}] ({}) -> {}  id={}",
            dev.name,
            dev.transport.badge_label(),
            format_khz(dev.current_sample_rate_hz),
            dev.supported_formats
                .iter()
                .map(|f| format!("{:.1}", f64::from(f.sample_rate_hz) / 1000.0))
                .collect::<Vec<_>>()
                .join(", "),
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
            .ok_or_else(|| format!("Unsupported or unreadable audio file header: {}", file.display()))?;
        let track_title = file
            .file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_else(|| "Local Track".to_string());
        coordinator.process_track(TrackAudioFormat {
            source_app: "Local File CLI".to_string(),
            track_title,
            sample_rate_hz: probed.sample_rate_hz,
            bit_depth: bit_depth.or(probed.bit_depth),
            detection_method: DetectionMethod::LocalFileHeader,
        });
    } else if let Some(rate_hz) = hz {
        coordinator.apply_manual_rate(rate_hz, bit_depth);
    } else {
        return Err("Provide either <HZ> or --from-file <PATH>".to_string());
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
            .unwrap_or_else(|| "Default Sink".to_string())
    );
    Ok(())
}

fn cmd_reset_rate(state_path: Option<PathBuf>) -> Result<(), String> {
    let mut coordinator = load_coordinator(state_path)?;
    coordinator.backend_mut().reset_clock_rate()?;
    println!("Reset PipeWire clock.force-rate to dynamic (0)");
    Ok(())
}

fn cmd_select_device(state_path: Option<PathBuf>, device_id: &str) -> Result<(), String> {
    let mut coordinator = load_coordinator(state_path)?;
    let target = if device_id.eq_ignore_ascii_case("auto") {
        None
    } else {
        Some(device_id.to_string())
    };
    coordinator.select_output_device(target.clone());
    println!(
        "Selected output device: {}",
        target.unwrap_or_else(|| "Auto (System Default)".to_string())
    );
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
                .map_err(|_| format!("Invalid ceiling `{value}`; pass Hz like 192000 or `off`"))?,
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

fn systemd_unit_contents(bin_path: &str) -> String {
    format!(
        "[Unit]\n\
Description=HiRes Switcher automatic PipeWire/ALSA sample rate daemon\n\
After=pipewire.service pipewire-pulse.service dbus.service\n\
\n\
[Service]\n\
Type=simple\n\
ExecStart={bin_path} run\n\
Restart=on-failure\n\
RestartSec=3\n\
\n\
[Install]\n\
WantedBy=default.target\n"
    )
}

fn cmd_install_service(dry_run: bool) -> Result<(), String> {
    let exe = env::current_exe()
        .map(|p| p.display().to_string())
        .unwrap_or_else(|_| "/usr/local/bin/hires-switcher".to_string());
    let unit = systemd_unit_contents(&exe);

    if dry_run {
        println!("{unit}");
        return Ok(());
    }

    let home = env::var("HOME").map_err(|_| "HOME is not set".to_string())?;
    let unit_path = PathBuf::from(home).join(".config/systemd/user/hires-switcher.service");
    if let Some(parent) = unit_path.parent() {
        fs::create_dir_all(parent)
            .map_err(|err| format!("Failed creating {}: {err}", parent.display()))?;
    }
    fs::write(&unit_path, &unit)
        .map_err(|err| format!("Failed writing {}: {err}", unit_path.display()))?;

    let _ = Command::new("systemctl")
        .args(["--user", "daemon-reload"])
        .status();
    let status = Command::new("systemctl")
        .args(["--user", "enable", "--now", "hires-switcher.service"])
        .status()
        .map_err(|err| format!("Failed running systemctl: {err}"))?;
    if !status.success() {
        return Err(format!("systemctl exited with status {status}"));
    }

    println!("Installed & started {}", unit_path.display());
    Ok(())
}

fn cmd_uninstall_service() -> Result<(), String> {
    let _ = Command::new("systemctl")
        .args(["--user", "disable", "--now", "hires-switcher.service"])
        .status();
    if let Ok(home) = env::var("HOME") {
        let unit_path = PathBuf::from(home).join(".config/systemd/user/hires-switcher.service");
        if unit_path.exists() {
            let _ = fs::remove_file(&unit_path);
        }
    }
    let _ = Command::new("systemctl")
        .args(["--user", "daemon-reload"])
        .status();
    println!("Removed hires-switcher systemd user service");
    Ok(())
}
