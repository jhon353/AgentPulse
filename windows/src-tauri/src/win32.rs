use tauri::WebviewWindow;

/// Applies Windows-native floating capsule styles:
/// - `WS_EX_TOOLWINDOW`: hides capsule from Alt+Tab and taskbar
/// - `WS_EX_NOACTIVATE`: prevents hovering/showing/toasts from stealing keyboard focus
/// - `WS_EX_TOPMOST`: stays floating above normal windows
#[cfg(target_os = "windows")]
pub fn configure_capsule_window(window: &WebviewWindow) {
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        GetWindowLongPtrW, SetWindowLongPtrW, SetWindowPos, GWL_EXSTYLE, HWND_TOPMOST,
        SWP_FRAMECHANGED, SWP_NOACTIVATE, SWP_NOMOVE, SWP_NOSIZE, WS_EX_APPWINDOW,
        WS_EX_NOACTIVATE, WS_EX_TOOLWINDOW, WS_EX_TOPMOST,
    };

    if let Ok(hwnd) = window.hwnd() {
        unsafe {
            let raw_hwnd = hwnd.0 as windows_sys::Win32::Foundation::HWND;
            let ex_style = GetWindowLongPtrW(raw_hwnd, GWL_EXSTYLE);
            let next_style = (ex_style & !(WS_EX_APPWINDOW as isize))
                | (WS_EX_TOOLWINDOW as isize)
                | (WS_EX_NOACTIVATE as isize)
                | (WS_EX_TOPMOST as isize);
            SetWindowLongPtrW(raw_hwnd, GWL_EXSTYLE, next_style);
            SetWindowPos(
                raw_hwnd,
                HWND_TOPMOST,
                0,
                0,
                0,
                0,
                SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_FRAMECHANGED,
            );
        }
    }
}

#[cfg(not(target_os = "windows"))]
pub fn configure_capsule_window(_window: &WebviewWindow) {}

/// Shows a floating window without stealing focus from the user's editor or terminal.
#[cfg(target_os = "windows")]
pub fn show_window_no_activate(window: &WebviewWindow) {
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        SetWindowPos, ShowWindow, HWND_TOPMOST, SWP_NOACTIVATE, SWP_NOMOVE, SWP_NOSIZE,
        SWP_SHOWWINDOW, SW_SHOWNOACTIVATE,
    };
    if let Ok(hwnd) = window.hwnd() {
        unsafe {
            let raw_hwnd = hwnd.0 as windows_sys::Win32::Foundation::HWND;
            ShowWindow(raw_hwnd, SW_SHOWNOACTIVATE);
            SetWindowPos(
                raw_hwnd,
                HWND_TOPMOST,
                0,
                0,
                0,
                0,
                SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW,
            );
        }
    } else {
        let _ = window.show();
    }
}

#[cfg(not(target_os = "windows"))]
pub fn show_window_no_activate(window: &WebviewWindow) {
    let _ = window.show();
}

/// Resolves the full executable path for a Windows process ID.
#[cfg(target_os = "windows")]
fn process_image_path(pid: u32) -> Option<std::path::PathBuf> {
    use std::ffi::OsString;
    use std::os::windows::ffi::OsStringExt;
    use windows_sys::Win32::Foundation::CloseHandle;
    use windows_sys::Win32::System::Threading::{
        OpenProcess, QueryFullProcessImageNameW, PROCESS_QUERY_LIMITED_INFORMATION,
    };

    unsafe {
        let handle = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid);
        if handle.is_null() {
            return None;
        }
        let mut buf = vec![0u16; 1024];
        let mut len = buf.len() as u32;
        let ok = QueryFullProcessImageNameW(handle, 0, buf.as_mut_ptr(), &mut len);
        CloseHandle(handle);
        if ok == 0 || len == 0 {
            return None;
        }
        let path = OsString::from_wide(&buf[..len as usize]);
        Some(std::path::PathBuf::from(path))
    }
}

/// Discovers bundled `codex.exe` binaries from all currently running official Codex/ChatGPT processes
/// (works even when the app is minimized to tray or `codex.exe` is running windowless).
/// Skips Store `WindowsApps` paths (which deny direct spawn).
#[cfg(target_os = "windows")]
pub fn find_running_codex_executables() -> Vec<std::path::PathBuf> {
    use std::ffi::OsString;
    use std::os::windows::ffi::OsStringExt;
    use windows_sys::Win32::Foundation::{CloseHandle, INVALID_HANDLE_VALUE};
    use windows_sys::Win32::System::Diagnostics::ToolHelp::{
        CreateToolhelp32Snapshot, Process32FirstW, Process32NextW, PROCESSENTRY32W,
        TH32CS_SNAPPROCESS,
    };

    let mut found: Vec<std::path::PathBuf> = Vec::new();
    unsafe {
        let snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
        if snap == INVALID_HANDLE_VALUE || snap.is_null() {
            return found;
        }
        let mut entry: PROCESSENTRY32W = std::mem::zeroed();
        entry.dwSize = std::mem::size_of::<PROCESSENTRY32W>() as u32;
        if Process32FirstW(snap, &mut entry) != 0 {
            loop {
                let end = entry
                    .szExeFile
                    .iter()
                    .position(|&c| c == 0)
                    .unwrap_or(entry.szExeFile.len());
                let exe_name = OsString::from_wide(&entry.szExeFile[..end])
                    .to_string_lossy()
                    .to_lowercase();
                if exe_name == "codex.exe" || exe_name == "chatgpt.exe" {
                    if let Some(img) = process_image_path(entry.th32ProcessID) {
                        let lower_full = img.to_string_lossy().replace('\\', "/").to_lowercase();
                        if !lower_full.contains("/windowsapps/") {
                            if exe_name == "codex.exe" {
                                if img.is_file() && !found.contains(&img) {
                                    found.push(img);
                                }
                            } else if let Some(dir) = img.parent() {
                                for cand in [dir.join("resources").join("codex.exe"), dir.join("codex.exe")] {
                                    if cand.is_file() && !found.contains(&cand) {
                                        found.push(cand);
                                    }
                                }
                            }
                        }
                    }
                }
                if Process32NextW(snap, &mut entry) == 0 {
                    break;
                }
            }
        }
        CloseHandle(snap);
    }
    found
}

#[cfg(not(target_os = "windows"))]
pub fn find_running_codex_executables() -> Vec<std::path::PathBuf> {
    Vec::new()
}

/// Builds a map of `pid -> lowercase executable filename` for all running processes.
/// Unlike `OpenProcess`, `CreateToolhelp32Snapshot` works across Windows elevation/UIPI boundaries
/// so a standard-user Agent Pulse process can still locate elevated `Antigravity.exe` / IDE windows.
#[cfg(target_os = "windows")]
fn snapshot_process_names() -> std::collections::HashMap<u32, String> {
    use std::collections::HashMap;
    use std::ffi::OsString;
    use std::os::windows::ffi::OsStringExt;
    use windows_sys::Win32::Foundation::{CloseHandle, INVALID_HANDLE_VALUE};
    use windows_sys::Win32::System::Diagnostics::ToolHelp::{
        CreateToolhelp32Snapshot, Process32FirstW, Process32NextW, PROCESSENTRY32W,
        TH32CS_SNAPPROCESS,
    };

    let mut map = HashMap::new();
    unsafe {
        let snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
        if snap == INVALID_HANDLE_VALUE || snap.is_null() {
            return map;
        }
        let mut entry: PROCESSENTRY32W = std::mem::zeroed();
        entry.dwSize = std::mem::size_of::<PROCESSENTRY32W>() as u32;
        if Process32FirstW(snap, &mut entry) != 0 {
            loop {
                let end = entry
                    .szExeFile
                    .iter()
                    .position(|&c| c == 0)
                    .unwrap_or(entry.szExeFile.len());
                let name = OsString::from_wide(&entry.szExeFile[..end])
                    .to_string_lossy()
                    .to_lowercase();
                map.insert(entry.th32ProcessID, name);
                if Process32NextW(snap, &mut entry) == 0 {
                    break;
                }
            }
        }
        CloseHandle(snap);
    }
    map
}

/// Brings an existing Windows application window to foreground, preferring executable name matches
/// (skipping Store `WindowsApps` duplicates when a standalone window exists) and falling back to title substrings.
#[cfg(target_os = "windows")]
pub fn focus_window_by_process_or_title(process_names: &[&str], title_keywords: &[&str]) -> bool {
    use std::collections::HashMap;
    use std::ffi::OsString;
    use std::os::windows::ffi::OsStringExt;
    use windows_sys::Win32::Foundation::{BOOL, HWND, LPARAM};
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        EnumWindows, GetWindowTextLengthW, GetWindowTextW, GetWindowThreadProcessId, IsIconic,
        IsWindowVisible, SetForegroundWindow, ShowWindow, SwitchToThisWindow, SW_RESTORE,
    };

    struct SearchCtx<'a> {
        process_names: &'a [&'a str],
        title_keywords: &'a [&'a str],
        pid_names: HashMap<u32, String>,
        best_standalone: Option<HWND>,
        best_process: Option<HWND>,
        best_title: Option<HWND>,
    }

    unsafe extern "system" fn enum_proc(hwnd: HWND, lparam: LPARAM) -> BOOL {
        if IsWindowVisible(hwnd) == 0 {
            return 1;
        }
        let len = GetWindowTextLengthW(hwnd);
        if len <= 0 {
            return 1;
        }
        let mut buf = vec![0u16; (len + 1) as usize];
        let copied = GetWindowTextW(hwnd, buf.as_mut_ptr(), buf.len() as i32);
        if copied <= 0 {
            return 1;
        }
        let title = OsString::from_wide(&buf[..copied as usize])
            .to_string_lossy()
            .to_lowercase();
        if title.contains("agent pulse") {
            return 1;
        }

        let ctx = &mut *(lparam as *mut SearchCtx);
        if !ctx.process_names.is_empty() {
            let mut pid: u32 = 0;
            GetWindowThreadProcessId(hwnd, &mut pid);
            if pid != 0 {
                let exe = ctx.pid_names.get(&pid).cloned().or_else(|| {
                    process_image_path(pid).and_then(|img| {
                        img.file_name()
                            .and_then(|n| n.to_str())
                            .map(|s| s.to_lowercase())
                    })
                });
                if let Some(exe) = exe {
                    if ctx.process_names.iter().any(|p| exe == p.to_lowercase()) {
                        let is_store = process_image_path(pid)
                            .map(|img| {
                                img.to_string_lossy()
                                    .replace('\\', "/")
                                    .to_lowercase()
                                    .contains("/windowsapps/")
                            })
                            .unwrap_or(false);
                        if !is_store {
                            ctx.best_standalone = Some(hwnd);
                            return 0;
                        }
                        if ctx.best_process.is_none() {
                            ctx.best_process = Some(hwnd);
                        }
                    }
                }
            }
        }
        if ctx.best_title.is_none()
            && ctx
                .title_keywords
                .iter()
                .any(|k| title.contains(&k.to_lowercase()))
        {
            ctx.best_title = Some(hwnd);
        }
        1
    }

    let pid_names = if process_names.is_empty() {
        HashMap::new()
    } else {
        snapshot_process_names()
    };
    let mut ctx = SearchCtx {
        process_names,
        title_keywords,
        pid_names,
        best_standalone: None,
        best_process: None,
        best_title: None,
    };
    unsafe {
        EnumWindows(Some(enum_proc), (&mut ctx as *mut SearchCtx) as LPARAM);
        let target = ctx.best_standalone.or(ctx.best_process).or(ctx.best_title);
        if let Some(hwnd) = target {
            if IsIconic(hwnd) != 0 {
                ShowWindow(hwnd, SW_RESTORE);
            }
            SwitchToThisWindow(hwnd, 1);
            SetForegroundWindow(hwnd);
            return true;
        }
    }
    false
}

#[cfg(not(target_os = "windows"))]
pub fn focus_window_by_process_or_title(
    _process_names: &[&str],
    _title_keywords: &[&str],
) -> bool {
    false
}

/// Attempts to bring an existing Windows application window (matched by title substring) to foreground.
pub fn focus_window_by_title(keywords: &[&str]) -> bool {
    focus_window_by_process_or_title(&[], keywords)
}

/// Opens a URI scheme (e.g. `codex://threads/<id>`, `orca://`, `antigravity://`) or local folder.
pub fn open_target(target: &str) -> bool {
    #[cfg(target_os = "windows")]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        std::process::Command::new("cmd.exe")
            .args(["/C", "start", "", target])
            .creation_flags(CREATE_NO_WINDOW)
            .spawn()
            .is_ok()
    }
    #[cfg(target_os = "macos")]
    {
        std::process::Command::new("open")
            .arg(target)
            .spawn()
            .is_ok()
    }
    #[cfg(all(not(target_os = "windows"), not(target_os = "macos")))]
    {
        std::process::Command::new("xdg-open")
            .arg(target)
            .spawn()
            .is_ok()
    }
}
