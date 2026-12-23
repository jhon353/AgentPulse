pub mod core;
pub mod monitor;
pub mod watcher;
pub mod win32;

use crate::core::{AgyUsage, CodexQuota, Provider, UsageSample, WindowKind};
use crate::monitor::{AppSnapshot, DisplayMode, Monitor, PendingNotification};
use crate::watcher::DirectoryWatcher;
use serde::Deserialize;
use std::collections::HashSet;
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tauri::menu::{Menu, MenuItem, PredefinedMenuItem};
use tauri::tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent};
use tauri::{AppHandle, Emitter, LogicalSize, Manager, PhysicalPosition, State, WindowEvent};
use tauri_plugin_autostart::ManagerExt as AutostartExt;
use tauri_plugin_clipboard_manager::ClipboardExt;
use tauri_plugin_notification::NotificationExt;

const CAPSULE_COLLAPSED: (f64, f64) = (388.0, 68.0);
const CAPSULE_TOAST: (f64, f64) = (444.0, 188.0);
const CAPSULE_DRAWER: (f64, f64) = (428.0, 558.0);
const WIDGET_SIZE: (f64, f64) = (368.0, 560.0);
const FULL_SIZE: (f64, f64) = (1080.0, 742.0);

struct SharedState {
    monitor: Arc<Mutex<Monitor>>,
    watcher: Arc<Mutex<DirectoryWatcher>>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct SettingsPatch {
    alerts: Option<bool>,
    capsule_enabled: Option<bool>,
    pinned: Option<bool>,
    compact_reminder_enabled: Option<bool>,
    compact_threshold: Option<i32>,
    agy_enabled: Option<bool>,
}

fn emit_state(app: &AppHandle, monitor: &Monitor) {
    let snap = monitor.snapshot();
    let _ = app.emit("pulse://state", &snap);
    if let Some(tray) = app.tray_by_id("agent-pulse-tray") {
        let mut tip = format!("Agent Pulse · {} 项进行中", snap.running_count);
        if snap.waiting_count > 0 {
            tip.push_str(&format!(" · {} 项待确认", snap.waiting_count));
        }
        let _ = tray.set_tooltip(Some(&tip));
    }
}

fn send_notifications(app: &AppHandle, list: Vec<PendingNotification>) {
    for n in list {
        let _ = app
            .notification()
            .builder()
            .title(&n.title)
            .body(&n.body)
            .show();
    }
}

fn position_capsule_top_center(app: &AppHandle, width: f64) {
    let Some(win) = app.get_webview_window("capsule") else {
        return;
    };
    let monitor_info = win
        .current_monitor()
        .ok()
        .flatten()
        .or_else(|| app.primary_monitor().ok().flatten());
    if let Some(m) = monitor_info {
        let scale = m.scale_factor();
        let pos = m.position();
        let size = m.size();
        let phys_w = (width * scale).round() as i32;
        let x = pos.x + ((size.width as i32) - phys_w) / 2;
        let y = pos.y + (8.0 * scale).round() as i32;
        let _ = win.set_position(PhysicalPosition::new(x, y));
    }
}

fn resize_capsule_preserving_center(app: &AppHandle, target_w: f64, target_h: f64) {
    let Some(win) = app.get_webview_window("capsule") else {
        return;
    };
    let scale = win.scale_factor().unwrap_or(1.0);
    let old_pos = win.outer_position().ok();
    let old_size = win.outer_size().ok();

    let _ = win.set_size(LogicalSize::new(target_w, target_h));

    if let (Some(pos), Some(size)) = (old_pos, old_size) {
        let new_phys_w = (target_w * scale).round() as i32;
        let new_phys_h = (target_h * scale).round() as i32;
        let center_x = pos.x + (size.width as i32) / 2;
        let mut next_x = center_x - new_phys_w / 2;
        let mut next_y = pos.y;

        if let Ok(Some(m)) = win.current_monitor() {
            let mpos = m.position();
            let msize = m.size();
            let min_x = mpos.x;
            let max_x = mpos.x + (msize.width as i32) - new_phys_w;
            let min_y = mpos.y;
            let max_y = mpos.y + (msize.height as i32) - new_phys_h;
            next_x = next_x.clamp(min_x, max_x.max(min_x));
            next_y = next_y.clamp(min_y, max_y.max(min_y));
        }
        let _ = win.set_position(PhysicalPosition::new(next_x, next_y));
    }
}

fn show_main_mode(app: &AppHandle, state: &SharedState, mode: DisplayMode, open_sheet: Option<&str>) {
    if let Ok(mut mon) = state.monitor.lock() {
        mon.mode = mode;
        emit_state(app, &mon);
    }
    if mode == DisplayMode::Capsule {
        if let Some(main) = app.get_webview_window("main") {
            let _ = main.hide();
        }
        if let Some(cap) = app.get_webview_window("capsule") {
            win32::show_window_no_activate(&cap);
        }
        return;
    }

    if let Some(main) = app.get_webview_window("main") {
        let (w, h) = match mode {
            DisplayMode::Widget => WIDGET_SIZE,
            DisplayMode::Full => FULL_SIZE,
            DisplayMode::Capsule => WIDGET_SIZE,
        };
        let _ = main.set_size(LogicalSize::new(w, h));
        if let Ok(mon) = state.monitor.lock() {
            let _ = main.set_always_on_top(mon.snapshot().pinned);
        }
        let _ = main.show();
        let _ = main.unminimize();
        let _ = main.set_focus();
        if let Some(sheet) = open_sheet {
            let _ = main.emit("pulse://open-sheet", sheet);
        }
    }
}

fn spawn_quota_syncs(app: AppHandle, monitor: Arc<Mutex<Monitor>>, force: bool) {
    let codex_login = monitor
        .lock()
        .ok()
        .and_then(|mut m| m.should_poll_codex_quota(force));
    if let Some(login) = codex_login {
        let app_c = app.clone();
        let mon_c = monitor.clone();
        let home = mon_c.lock().map(|m| m.home.clone()).unwrap_or_default();
        tauri::async_runtime::spawn_blocking(move || {
            let result = CodexQuota::fetch(&home, Duration::from_secs(15));
            let notifs = if let Ok(mut mon) = mon_c.lock() {
                let n = mon.apply_codex_quota(login, result);
                emit_state(&app_c, &mon);
                n
            } else {
                Vec::new()
            };
            send_notifications(&app_c, notifs);
        });
    }

    let should_agy = monitor
        .lock()
        .ok()
        .map(|mut m| m.should_poll_agy(force))
        .unwrap_or(false);
    if should_agy {
        let app_a = app.clone();
        let mon_a = monitor.clone();
        let home = mon_a.lock().map(|m| m.home.clone()).unwrap_or_default();
        tauri::async_runtime::spawn_blocking(move || {
            let result = AgyUsage::new(home).fetch();
            let notifs = if let Ok(mut mon) = mon_a.lock() {
                let n = mon.apply_agy_result(result);
                emit_state(&app_a, &mon);
                n
            } else {
                Vec::new()
            };
            send_notifications(&app_a, notifs);
        });
    }
}

#[tauri::command]
fn get_snapshot(state: State<'_, SharedState>) -> AppSnapshot {
    state.monitor.lock().unwrap().snapshot()
}

#[tauri::command]
fn refresh_now(app: AppHandle, state: State<'_, SharedState>, force_usage: bool) -> AppSnapshot {
    let providers: HashSet<Provider> = Provider::ALL.into_iter().collect();
    let notifs = {
        let mut mon = state.monitor.lock().unwrap();
        let n = mon.poll_readers(&providers);
        emit_state(&app, &mon);
        n
    };
    send_notifications(&app, notifs);
    spawn_quota_syncs(app.clone(), state.monitor.clone(), force_usage);
    state.monitor.lock().unwrap().snapshot()
}

#[tauri::command]
fn set_display_mode(
    app: AppHandle,
    state: State<'_, SharedState>,
    mode: DisplayMode,
    open_sheet: Option<String>,
) {
    show_main_mode(&app, &state, mode, open_sheet.as_deref());
}

#[tauri::command]
fn set_capsule_view_state(app: AppHandle, view_state: String) {
    let (w, h) = match view_state.as_str() {
        "drawer" => CAPSULE_DRAWER,
        "toast" => CAPSULE_TOAST,
        _ => CAPSULE_COLLAPSED,
    };
    resize_capsule_preserving_center(&app, w, h);
}

#[tauri::command]
fn snap_capsule_top_center(app: AppHandle, state: State<'_, SharedState>) {
    position_capsule_top_center(&app, CAPSULE_COLLAPSED.0);
    if let Ok(mut mon) = state.monitor.lock() {
        mon.set_capsule_position(None);
    }
}

#[tauri::command]
fn save_capsule_position(app: AppHandle, state: State<'_, SharedState>) {
    if let Some(cap) = app.get_webview_window("capsule") {
        if let Ok(pos) = cap.outer_position() {
            if let Ok(mut mon) = state.monitor.lock() {
                mon.set_capsule_position(Some((pos.x, pos.y)));
            }
        }
    }
}

#[tauri::command]
fn set_provider(app: AppHandle, state: State<'_, SharedState>, provider: Provider) -> AppSnapshot {
    let mut mon = state.monitor.lock().unwrap();
    mon.provider = provider;
    emit_state(&app, &mon);
    mon.snapshot()
}

#[tauri::command]
fn toggle_demo(app: AppHandle, state: State<'_, SharedState>) -> AppSnapshot {
    let mut mon = state.monitor.lock().unwrap();
    mon.toggle_demo();
    emit_state(&app, &mon);
    mon.snapshot()
}

#[tauri::command]
fn finish_demo_run(app: AppHandle, state: State<'_, SharedState>, id: String) -> AppSnapshot {
    let mut mon = state.monitor.lock().unwrap();
    mon.finish_demo_run(&id);
    emit_state(&app, &mon);
    mon.snapshot()
}

#[tauri::command]
fn trigger_demo_waiting(app: AppHandle, state: State<'_, SharedState>) -> AppSnapshot {
    let mut mon = state.monitor.lock().unwrap();
    mon.trigger_demo_waiting();
    emit_state(&app, &mon);
    mon.snapshot()
}

#[tauri::command]
fn acknowledge_runs(app: AppHandle, state: State<'_, SharedState>, ids: Vec<String>) -> AppSnapshot {
    let mut mon = state.monitor.lock().unwrap();
    mon.acknowledge(&ids);
    emit_state(&app, &mon);
    mon.snapshot()
}

#[tauri::command]
fn dismiss_waiting_runs(
    app: AppHandle,
    state: State<'_, SharedState>,
    ids: Vec<String>,
) -> AppSnapshot {
    let mut mon = state.monitor.lock().unwrap();
    mon.dismiss_waiting(&ids);
    emit_state(&app, &mon);
    mon.snapshot()
}

#[tauri::command]
fn dismiss_toast(app: AppHandle, state: State<'_, SharedState>) -> AppSnapshot {
    let mut mon = state.monitor.lock().unwrap();
    mon.dismiss_toast();
    emit_state(&app, &mon);
    mon.snapshot()
}

#[tauri::command]
fn open_session(app: AppHandle, state: State<'_, SharedState>, id: String) -> AppSnapshot {
    let mut mon = state.monitor.lock().unwrap();
    mon.open_session(&id);
    emit_state(&app, &mon);
    mon.snapshot()
}

#[tauri::command]
fn open_folder(state: State<'_, SharedState>, folder: String) {
    let mon = state.monitor.lock().unwrap();
    mon.open_folder(&folder);
}

#[tauri::command]
fn trigger_compaction(app: AppHandle, state: State<'_, SharedState>, id: String) -> AppSnapshot {
    let _ = app.clipboard().write_text("/compact");
    let _ = app.emit("pulse://copy-hud", "/compact");
    let mon_arc = state.monitor.clone();
    let app_clone = app.clone();
    let id_clone = id.clone();
    tauri::async_runtime::spawn(async move {
        tokio::time::sleep(Duration::from_millis(260)).await;
        if let Ok(mut mon) = mon_arc.lock() {
            mon.open_session(&id_clone);
            emit_state(&app_clone, &mon);
        }
    });
    state.monitor.lock().unwrap().snapshot()
}

#[tauri::command]
fn update_settings(
    app: AppHandle,
    state: State<'_, SharedState>,
    patch: SettingsPatch,
) -> AppSnapshot {
    let snap = {
        let mut mon = state.monitor.lock().unwrap();
        mon.update_settings(
            patch.alerts,
            patch.capsule_enabled,
            patch.pinned,
            patch.compact_reminder_enabled,
            patch.compact_threshold,
            patch.agy_enabled,
        );
        emit_state(&app, &mon);
        mon.snapshot()
    };
    if let Some(enabled) = patch.capsule_enabled {
        if let Some(cap) = app.get_webview_window("capsule") {
            if enabled {
                win32::show_window_no_activate(&cap);
            } else {
                let _ = cap.hide();
            }
        }
    }
    if let Some(pinned) = patch.pinned {
        if let Some(main) = app.get_webview_window("main") {
            let _ = main.set_always_on_top(pinned);
        }
    }
    if patch.agy_enabled == Some(true) {
        spawn_quota_syncs(app.clone(), state.monitor.clone(), true);
    }
    snap
}

#[tauri::command]
fn set_launch_at_login(
    app: AppHandle,
    state: State<'_, SharedState>,
    enabled: bool,
) -> AppSnapshot {
    let autolaunch = app.autolaunch();
    let _ = if enabled {
        autolaunch.enable()
    } else {
        autolaunch.disable()
    };
    let actual = autolaunch.is_enabled().unwrap_or(enabled);
    let mut mon = state.monitor.lock().unwrap();
    mon.launch_at_login = actual;
    emit_state(&app, &mon);
    mon.snapshot()
}

#[tauri::command]
fn record_manual_sample(
    app: AppHandle,
    state: State<'_, SharedState>,
    sample: UsageSample,
) -> AppSnapshot {
    let mut mon = state.monitor.lock().unwrap();
    mon.record_manual(sample);
    emit_state(&app, &mon);
    mon.snapshot()
}

#[tauri::command]
fn remove_manual_sample(
    app: AppHandle,
    state: State<'_, SharedState>,
    date: f64,
    provider: Provider,
    kind: WindowKind,
) -> AppSnapshot {
    let mut mon = state.monitor.lock().unwrap();
    mon.remove_manual(date, provider, kind);
    emit_state(&app, &mon);
    mon.snapshot()
}

#[tauri::command]
fn add_custom_codex_root(
    app: AppHandle,
    state: State<'_, SharedState>,
    path: String,
) -> AppSnapshot {
    let added = {
        let mut mon = state.monitor.lock().unwrap();
        mon.add_custom_codex_root(&path)
    };
    if added {
        let roots = state.monitor.lock().unwrap().custom_root_paths();
        let labels = {
            let mut w = state.watcher.lock().unwrap();
            w.rebuild(&roots);
            w.active_labels()
        };
        let mut mon = state.monitor.lock().unwrap();
        mon.set_watch_labels(labels);
        let mut set = HashSet::new();
        set.insert(Provider::Codex);
        let notifs = mon.poll_readers(&set);
        emit_state(&app, &mon);
        send_notifications(&app, notifs);
    } else {
        let mon = state.monitor.lock().unwrap();
        emit_state(&app, &mon);
    }
    state.monitor.lock().unwrap().snapshot()
}

#[tauri::command]
fn remove_custom_codex_root(
    app: AppHandle,
    state: State<'_, SharedState>,
    path: String,
) -> AppSnapshot {
    {
        let mut mon = state.monitor.lock().unwrap();
        mon.remove_custom_codex_root(&path);
    }
    let roots = state.monitor.lock().unwrap().custom_root_paths();
    let labels = {
        let mut w = state.watcher.lock().unwrap();
        w.rebuild(&roots);
        w.active_labels()
    };
    let mut mon = state.monitor.lock().unwrap();
    mon.set_watch_labels(labels);
    let mut set = HashSet::new();
    set.insert(Provider::Codex);
    let notifs = mon.poll_readers(&set);
    emit_state(&app, &mon);
    send_notifications(&app, notifs);
    mon.snapshot()
}

pub fn run() {
    let args: Vec<String> = std::env::args().collect();
    if args.iter().any(|a| a == "--check-codex" || a == "--check") {
        let codex_only = args.iter().any(|a| a == "--check-codex");
        std::process::exit(monitor::run_cli_diagnostics(codex_only));
    }

    let (watch_tx, mut watch_rx) = tokio::sync::mpsc::unbounded_channel::<HashSet<Provider>>();
    let monitor = Arc::new(Mutex::new(Monitor::new()));
    let home = monitor.lock().unwrap().home.clone();
    let watcher = Arc::new(Mutex::new(DirectoryWatcher::new(home, watch_tx)));

    let mon_setup = monitor.clone();
    let watch_setup = watcher.clone();

    tauri::Builder::default()
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_notification::init())
        .plugin(tauri_plugin_clipboard_manager::init())
        .plugin(tauri_plugin_opener::init())
        .plugin(tauri_plugin_autostart::init(
            tauri_plugin_autostart::MacosLauncher::LaunchAgent,
            None,
        ))
        .manage(SharedState {
            monitor: monitor.clone(),
            watcher: watcher.clone(),
        })
        .setup(move |app| {
            let handle = app.handle().clone();

            // Sync autostart status
            if let Ok(enabled) = app.autolaunch().is_enabled() {
                if let Ok(mut m) = mon_setup.lock() {
                    m.launch_at_login = enabled;
                }
            }

            // Configure floating horizontal capsule window
            if let Some(cap) = app.get_webview_window("capsule") {
                win32::configure_capsule_window(&cap);
                let saved_pos = mon_setup.lock().ok().and_then(|m| m.capsule_position());
                let enabled = mon_setup
                    .lock()
                    .map(|m| m.snapshot().capsule_enabled)
                    .unwrap_or(true);
                if let Some((x, y)) = saved_pos {
                    let _ = cap.set_position(PhysicalPosition::new(x, y));
                } else {
                    position_capsule_top_center(&handle, CAPSULE_COLLAPSED.0);
                }
                if enabled {
                    win32::show_window_no_activate(&cap);
                } else {
                    let _ = cap.hide();
                }
            }

            // Close main window -> hide to tray + capsule instead of quitting
            if let Some(main_win) = app.get_webview_window("main") {
                let main_clone = main_win.clone();
                main_win.on_window_event(move |event| {
                    if let WindowEvent::CloseRequested { api, .. } = event {
                        api.prevent_close();
                        let _ = main_clone.hide();
                    }
                });
            }

            // System tray icon + context menu
            let item_capsule =
                MenuItem::with_id(app, "toggle-capsule", "显示/隐藏悬浮横条胶囊", true, None::<&str>)?;
            let item_snap =
                MenuItem::with_id(app, "snap-capsule", "胶囊吸顶居中", true, None::<&str>)?;
            let sep1 = PredefinedMenuItem::separator(app)?;
            let item_widget =
                MenuItem::with_id(app, "open-widget", "打开独立小组件", true, None::<&str>)?;
            let item_full =
                MenuItem::with_id(app, "open-full", "打开完整双栏面板", true, None::<&str>)?;
            let sep2 = PredefinedMenuItem::separator(app)?;
            let item_demo =
                MenuItem::with_id(app, "toggle-demo", "切换演示模式", true, None::<&str>)?;
            let item_refresh =
                MenuItem::with_id(app, "refresh", "立即刷新", true, None::<&str>)?;
            let item_settings =
                MenuItem::with_id(app, "open-settings", "连接与提醒设置…", true, None::<&str>)?;
            let sep3 = PredefinedMenuItem::separator(app)?;
            let item_quit = MenuItem::with_id(app, "quit", "退出 Agent Pulse", true, None::<&str>)?;

            let tray_menu = Menu::with_items(
                app,
                &[
                    &item_capsule,
                    &item_snap,
                    &sep1,
                    &item_widget,
                    &item_full,
                    &sep2,
                    &item_demo,
                    &item_refresh,
                    &item_settings,
                    &sep3,
                    &item_quit,
                ],
            )?;

            let mut tray_builder = TrayIconBuilder::with_id("agent-pulse-tray")
                .menu(&tray_menu)
                .tooltip("Agent Pulse · 监控 Codex & Antigravity")
                .on_menu_event(|app, event| {
                    let state = app.state::<SharedState>();
                    match event.id().as_ref() {
                        "toggle-capsule" => {
                            let next = !state.monitor.lock().unwrap().snapshot().capsule_enabled;
                            {
                                let mut mon = state.monitor.lock().unwrap();
                                mon.update_settings(None, Some(next), None, None, None, None);
                                emit_state(app, &mon);
                            }
                            if let Some(cap) = app.get_webview_window("capsule") {
                                if next {
                                    win32::show_window_no_activate(&cap);
                                } else {
                                    let _ = cap.hide();
                                }
                            }
                        }
                        "snap-capsule" => {
                            position_capsule_top_center(app, CAPSULE_COLLAPSED.0);
                            if let Ok(mut mon) = state.monitor.lock() {
                                mon.set_capsule_position(None);
                            }
                        }
                        "open-widget" => show_main_mode(app, &state, DisplayMode::Widget, None),
                        "open-full" => show_main_mode(app, &state, DisplayMode::Full, None),
                        "toggle-demo" => {
                            let mut mon = state.monitor.lock().unwrap();
                            mon.toggle_demo();
                            emit_state(app, &mon);
                        }
                        "refresh" => {
                            let all: HashSet<Provider> = Provider::ALL.into_iter().collect();
                            let notifs = {
                                let mut mon = state.monitor.lock().unwrap();
                                let n = mon.poll_readers(&all);
                                emit_state(app, &mon);
                                n
                            };
                            send_notifications(app, notifs);
                            spawn_quota_syncs(app.clone(), state.monitor.clone(), true);
                        }
                        "open-settings" => {
                            show_main_mode(app, &state, DisplayMode::Full, Some("settings"));
                        }
                        "quit" => {
                            app.exit(0);
                        }
                        _ => {}
                    }
                })
                .on_tray_icon_event(|tray, event| {
                    if let TrayIconEvent::Click {
                        button: MouseButton::Left,
                        button_state: MouseButtonState::Up,
                        ..
                    } = event
                    {
                        let app = tray.app_handle();
                        let state = app.state::<SharedState>();
                        if let Some(main) = app.get_webview_window("main") {
                            if main.is_visible().unwrap_or(false) {
                                let _ = main.hide();
                            } else {
                                show_main_mode(app, &state, DisplayMode::Widget, None);
                            }
                        }
                    }
                });

            if let Some(icon) = app.default_window_icon() {
                tray_builder = tray_builder.icon(icon.clone());
            }
            let _ = tray_builder.build(app)?;

            // Start directory watcher
            {
                let roots = mon_setup.lock().unwrap().custom_root_paths();
                let labels = {
                    let mut w = watch_setup.lock().unwrap();
                    w.rebuild(&roots);
                    w.active_labels()
                };
                mon_setup.lock().unwrap().set_watch_labels(labels);
            }

            // Debounced file-watch consumer
            let handle_watch = handle.clone();
            let mon_watch = mon_setup.clone();
            tauri::async_runtime::spawn(async move {
                let mut pending = HashSet::<Provider>::new();
                while let Some(batch) = watch_rx.recv().await {
                    pending.extend(batch);
                    tokio::time::sleep(Duration::from_millis(650)).await;
                    while let Ok(more) = watch_rx.try_recv() {
                        pending.extend(more);
                    }
                    let dirty = std::mem::take(&mut pending);
                    let mon_bg = mon_watch.clone();
                    let app_bg = handle_watch.clone();
                    let _ = tauri::async_runtime::spawn_blocking(move || {
                        let notifs = if let Ok(mut mon) = mon_bg.lock() {
                            let n = mon.poll_readers(&dirty);
                            emit_state(&app_bg, &mon);
                            n
                        } else {
                            Vec::new()
                        };
                        send_notifications(&app_bg, notifs);
                    })
                    .await;
                }
            });

            // Adaptive polling loop (8s when running, 30s idle + watcher maintenance)
            let handle_poll = handle.clone();
            let mon_poll = mon_setup.clone();
            let watcher_poll = watch_setup.clone();
            tauri::async_runtime::spawn(async move {
                let mut ticks: u64 = 0;
                loop {
                    let all: HashSet<Provider> = Provider::ALL.into_iter().collect();
                    let mon_bg = mon_poll.clone();
                    let app_bg = handle_poll.clone();
                    let running = tauri::async_runtime::spawn_blocking(move || {
                        let (notifs, running) = if let Ok(mut mon) = mon_bg.lock() {
                            let n = mon.poll_readers(&all);
                            emit_state(&app_bg, &mon);
                            (n, mon.running_count())
                        } else {
                            (Vec::new(), 0)
                        };
                        send_notifications(&app_bg, notifs);
                        running
                    })
                    .await
                    .unwrap_or(0);

                    spawn_quota_syncs(handle_poll.clone(), mon_poll.clone(), ticks == 0);

                    ticks += 1;
                    if ticks % 4 == 0 {
                        if let Ok(roots) = mon_poll.lock().map(|m| m.custom_root_paths()) {
                            let labels = if let Ok(mut w) = watcher_poll.lock() {
                                w.rebuild(&roots);
                                Some(w.active_labels())
                            } else {
                                None
                            };
                            if let (Some(labels), Ok(mut mon)) = (labels, mon_poll.lock()) {
                                mon.set_watch_labels(labels);
                            }
                        }
                    }

                    let sleep_secs = if running > 0 { 8 } else { 30 };
                    tokio::time::sleep(Duration::from_secs(sleep_secs)).await;
                }
            });

            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            get_snapshot,
            refresh_now,
            set_display_mode,
            set_capsule_view_state,
            snap_capsule_top_center,
            save_capsule_position,
            set_provider,
            toggle_demo,
            finish_demo_run,
            trigger_demo_waiting,
            acknowledge_runs,
            dismiss_waiting_runs,
            dismiss_toast,
            open_session,
            open_folder,
            trigger_compaction,
            update_settings,
            set_launch_at_login,
            record_manual_sample,
            remove_manual_sample,
            add_custom_codex_root,
            remove_custom_codex_root,
        ])
        .run(tauri::generate_context!())
        .expect("error while running Agent Pulse");
}
