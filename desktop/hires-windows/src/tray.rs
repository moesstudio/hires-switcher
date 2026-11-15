#![cfg(windows)]

use crate::smtc::poll_active_smtc_track;
use crate::startup::{is_startup_enabled, set_startup_enabled};
use crate::wasapi::WasapiBackend;
use hires_core_rs::coordinator::{AppSnapshot, SwitchCoordinator};
use hires_core_rs::models::format_khz;
use muda::{CheckMenuItem, Menu, MenuEvent, MenuItem, PredefinedMenuItem, Submenu};
use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::Duration;
use tray_icon::{Icon, TrayIconBuilder};
use windows::Win32::System::Console::FreeConsole;
use windows::Win32::UI::WindowsAndMessaging::{
    DispatchMessageW, PeekMessageW, PostQuitMessage, TranslateMessage, MSG, PM_REMOVE,
};

const ICON_PNG: &[u8] = include_bytes!("../../../Sources/HiResSwitcher/Resources/AppIconPreview.png");
const QUICK_RATES_HZ: &[u32] = &[
    44_100, 48_000, 88_200, 96_000, 176_400, 192_000, 352_800, 384_000,
];
const CEILING_OPTIONS: &[(Option<u32>, &str)] = &[
    (None, "Unlimited (Native Max)"),
    (Some(96_000), "96.0 kHz"),
    (Some(192_000), "192.0 kHz"),
    (Some(384_000), "384.0 kHz"),
];

enum MenuAction {
    TogglePause,
    ApplyRate(u32),
    SetCeiling(Option<u32>),
    SelectDevice(Option<String>),
    ToggleBitDepth,
    ToggleStartup,
    RefreshDevices,
    Quit,
}

pub fn run_tray(coordinator: SwitchCoordinator<WasapiBackend>) -> Result<(), String> {
    // Detach console window when started as Windows System Tray app so no terminal stays open.
    unsafe {
        let _ = FreeConsole();
    }

    let icon = load_tray_icon()?;
    let shared = Arc::new(Mutex::new(coordinator));
    let mut actions = HashMap::<String, MenuAction>::new();
    let initial_snapshot = shared.lock().unwrap().snapshot();
    let menu = build_menu(&initial_snapshot, &mut actions);
    let mut last_signature = snapshot_signature(&initial_snapshot);

    let tray = TrayIconBuilder::new()
        .with_menu(Box::new(menu))
        .with_tooltip(format_tooltip(&initial_snapshot))
        .with_icon(icon)
        .build()
        .map_err(|err| format!("Failed creating Windows tray icon: {err}"))?;

    // Background watcher checks SMTC active playback changes every 1.2s without touching GUI thread.
    let worker_shared = Arc::clone(&shared);
    thread::spawn(move || loop {
        if let Some(track) = poll_active_smtc_track() {
            if let Ok(mut guard) = worker_shared.lock() {
                guard.process_track(track);
            }
        }
        thread::sleep(Duration::from_millis(1200));
    });

    let menu_rx = MenuEvent::receiver();
    loop {
        unsafe {
            let mut msg = MSG::default();
            while PeekMessageW(&mut msg, None, 0, 0, PM_REMOVE).as_bool() {
                let _ = TranslateMessage(&msg);
                DispatchMessageW(&msg);
            }
        }

        while let Ok(event) = menu_rx.try_recv() {
            let id_str = event.id.0.clone();
            if let Some(action) = actions.get(&id_str) {
                match action {
                    MenuAction::TogglePause => shared.lock().unwrap().toggle_paused(),
                    MenuAction::ApplyRate(hz) => shared.lock().unwrap().apply_manual_rate(*hz, None),
                    MenuAction::SetCeiling(cap) => {
                        shared.lock().unwrap().set_max_sample_rate_ceiling(*cap);
                    }
                    MenuAction::SelectDevice(dev_id) => {
                        shared.lock().unwrap().select_output_device(dev_id.clone());
                    }
                    MenuAction::ToggleBitDepth => {
                        shared.lock().unwrap().toggle_bit_depth_switching();
                    }
                    MenuAction::ToggleStartup => {
                        let next = !is_startup_enabled();
                        let _ = set_startup_enabled(next);
                    }
                    MenuAction::RefreshDevices => shared.lock().unwrap().refresh_devices(),
                    MenuAction::Quit => {
                        unsafe { PostQuitMessage(0); }
                        return Ok(());
                    }
                }

                let snap = shared.lock().unwrap().snapshot();
                last_signature = snapshot_signature(&snap);
                let _ = tray.set_tooltip(Some(format_tooltip(&snap)));
                actions.clear();
                tray.set_menu(Some(Box::new(build_menu(&snap, &mut actions))));
            }
        }

        if let Ok(guard) = shared.lock() {
            let snap = guard.snapshot();
            let sig = snapshot_signature(&snap);
            if sig != last_signature {
                last_signature = sig;
                let _ = tray.set_tooltip(Some(format_tooltip(&snap)));
                actions.clear();
                tray.set_menu(Some(Box::new(build_menu(&snap, &mut actions))));
            }
        }

        thread::sleep(Duration::from_millis(80));
    }
}

fn load_tray_icon() -> Result<Icon, String> {
    let img = image::load_from_memory(ICON_PNG)
        .map_err(|err| format!("Failed decoding tray icon PNG: {err}"))?
        .resize_exact(64, 64, image::imageops::FilterType::Lanczos3)
        .into_rgba8();
    let (width, height) = img.dimensions();
    Icon::from_rgba(img.into_raw(), width, height)
        .map_err(|err| format!("Failed building tray Icon: {err}"))
}

fn format_tooltip(snap: &AppSnapshot) -> String {
    let dev = snap
        .active_device
        .as_ref()
        .map(|d| d.name.as_str())
        .unwrap_or("No DAC");
    let mode = if snap.preferences.auto_switch_paused {
        "Paused"
    } else {
        "Auto"
    };
    format!("HiRes Switcher — {} · {} ({mode})", format_khz(snap.latest_sample_rate_hz), dev)
}

fn snapshot_signature(snap: &AppSnapshot) -> String {
    format!(
        "{}|{:?}|{}|{:?}|{}|{}|{}",
        snap.latest_sample_rate_hz,
        snap.latest_bit_depth,
        snap.preferences.auto_switch_paused,
        snap.preferences.max_sample_rate_hz,
        snap.preferences.bit_depth_switching_enabled,
        snap.active_device.as_ref().map(|d| d.id.as_str()).unwrap_or(""),
        snap.recent_switches.len()
    )
}

fn build_menu(snap: &AppSnapshot, actions: &mut HashMap<String, MenuAction>) -> Menu {
    let menu = Menu::new();
    let dev_name = snap
        .active_device
        .as_ref()
        .map(|d| d.name.as_str())
        .unwrap_or("No Active DAC");
    let depth_txt = snap
        .latest_bit_depth
        .map(|b| format!(" · {b}-bit"))
        .unwrap_or_default();
    let status_header = MenuItem::new(
        format!(
            "{}{depth_txt} — {dev_name}",
            format_khz(snap.latest_sample_rate_hz)
        ),
        false,
        None,
    );
    let _ = menu.append(&status_header);

    if let Some(track) = &snap.recent_track_title {
        let app = snap.recent_source_app.as_deref().unwrap_or("Media");
        let _ = menu.append(&MenuItem::new(format!("{app}: {track}"), false, None));
    }
    let _ = menu.append(&PredefinedMenuItem::separator());

    let pause_item = MenuItem::new(
        if snap.preferences.auto_switch_paused {
            "Resume Auto-Switching"
        } else {
            "Pause Auto-Switching"
        },
        true,
        None,
    );
    actions.insert(pause_item.id().0.clone(), MenuAction::TogglePause);
    let _ = menu.append(&pause_item);

    // Quick Manual Sample Rate Override submenu
    let rate_sub = Submenu::new("Set Sample Rate Manually", true);
    for &hz in QUICK_RATES_HZ {
        let checked = snap.latest_sample_rate_hz == hz;
        let item = CheckMenuItem::new(format_khz(hz), true, checked, None);
        actions.insert(item.id().0.clone(), MenuAction::ApplyRate(hz));
        let _ = rate_sub.append(&item);
    }
    let _ = menu.append(&rate_sub);

    // Max Sample Rate Ceiling submenu
    let cap_sub = Submenu::new("Max Sample Rate Ceiling", true);
    for &(cap, label) in CEILING_OPTIONS {
        let checked = snap.preferences.max_sample_rate_hz == cap;
        let item = CheckMenuItem::new(label, true, checked, None);
        actions.insert(item.id().0.clone(), MenuAction::SetCeiling(cap));
        let _ = cap_sub.append(&item);
    }
    let _ = menu.append(&cap_sub);

    // Output Device submenu
    let dev_sub = Submenu::new("Output Device", true);
    let auto_item = CheckMenuItem::new(
        "Auto (System Default)",
        true,
        snap.preferences.selected_device_id.is_none(),
        None,
    );
    actions.insert(auto_item.id().0.clone(), MenuAction::SelectDevice(None));
    let _ = dev_sub.append(&auto_item);
    for dev in &snap.available_devices {
        let selected = snap.preferences.selected_device_id.as_deref() == Some(dev.id.as_str());
        let item = CheckMenuItem::new(
            format!("{} [{}]", dev.name, dev.transport.badge_label()),
            true,
            selected,
            None,
        );
        actions.insert(
            item.id().0.clone(),
            MenuAction::SelectDevice(Some(dev.id.clone())),
        );
        let _ = dev_sub.append(&item);
    }
    let _ = menu.append(&dev_sub);

    // Recent Switches submenu
    let hist_sub = Submenu::new("Recent Switches", true);
    if snap.recent_switches.is_empty() {
        let _ = hist_sub.append(&MenuItem::new("No switches yet", false, None));
    } else {
        for item in snap.recent_switches.iter().take(6) {
            let line = format!(
                "{} -> {} ({})",
                format_khz(item.previous_rate_hz),
                format_khz(item.applied_rate_hz),
                item.source_app
            );
            let _ = hist_sub.append(&MenuItem::new(line, false, None));
        }
    }
    let _ = menu.append(&hist_sub);
    let _ = menu.append(&PredefinedMenuItem::separator());

    let bit_item = CheckMenuItem::new(
        "Bit Depth Switching",
        true,
        snap.preferences.bit_depth_switching_enabled,
        None,
    );
    actions.insert(bit_item.id().0.clone(), MenuAction::ToggleBitDepth);
    let _ = menu.append(&bit_item);

    let startup_item = CheckMenuItem::new(
        "Launch at Windows Startup",
        true,
        is_startup_enabled(),
        None,
    );
    actions.insert(startup_item.id().0.clone(), MenuAction::ToggleStartup);
    let _ = menu.append(&startup_item);

    let refresh_item = MenuItem::new("Refresh Devices", true, None);
    actions.insert(refresh_item.id().0.clone(), MenuAction::RefreshDevices);
    let _ = menu.append(&refresh_item);

    let _ = menu.append(&PredefinedMenuItem::separator());
    let quit_item = MenuItem::new("Quit HiRes Switcher", true, None);
    actions.insert(quit_item.id().0.clone(), MenuAction::Quit);
    let _ = menu.append(&quit_item);

    menu
}
