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

/// Attempts to bring an existing Windows application window (matched by title substring) to foreground.
#[cfg(target_os = "windows")]
pub fn focus_window_by_title(keywords: &[&str]) -> bool {
    use std::ffi::OsString;
    use std::os::windows::ffi::OsStringExt;
    use windows_sys::Win32::Foundation::{BOOL, HWND, LPARAM};
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        EnumWindows, GetWindowTextLengthW, GetWindowTextW, IsIconic, IsWindowVisible,
        SetForegroundWindow, ShowWindow, SW_RESTORE,
    };

    struct SearchCtx<'a> {
        keywords: &'a [&'a str],
        found: Option<HWND>,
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
        let ctx = &mut *(lparam as *mut SearchCtx);
        if ctx.keywords.iter().any(|k| title.contains(&k.to_lowercase()))
            && !title.contains("agent pulse")
        {
            ctx.found = Some(hwnd);
            return 0;
        }
        1
    }

    let mut ctx = SearchCtx {
        keywords,
        found: None,
    };
    unsafe {
        EnumWindows(Some(enum_proc), (&mut ctx as *mut SearchCtx) as LPARAM);
        if let Some(hwnd) = ctx.found {
            if IsIconic(hwnd) != 0 {
                ShowWindow(hwnd, SW_RESTORE);
            }
            SetForegroundWindow(hwnd);
            return true;
        }
    }
    false
}

#[cfg(not(target_os = "windows"))]
pub fn focus_window_by_title(_keywords: &[&str]) -> bool {
    false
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
