# Agent Pulse for Windows

> 面向 Windows 10 / 11 的轻量级悬浮横条胶囊 + 独立小组件 + 双栏工作台（基于 **Tauri v2 + Rust + React**），实时监控 **Codex（含 Orca / 自定义与 WSL 目录）** 与 **Antigravity** 的任务状态、待审批提醒与 5 小时/每周额度预测。

## Windows 专属设计

- **悬浮横条胶囊（替代 macOS 刘海）**：默认顶部居中常驻，采用 Win32 `WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW | WS_EX_TOPMOST` 样式——不占任务栏与 `Alt+Tab`，滑出待审批/完成提醒绝不抢占编辑器焦点；支持自由拖拽停靠与一键「吸顶居中」。
- **三种视图无缝切换**：
  - `Ctrl+1`：收起为悬浮横条胶囊（单击胶囊向下展开快捷抽屉，双击直达完整面板）
  - `Ctrl+2`：独立桌面小组件
  - `Ctrl+3` / `Ctrl+\`：完整双栏工作台
- **零黑框后台轮询**：通过 `CREATE_NO_WINDOW` 静默调用 `codex.exe` / `codex.cmd` 与 `agy.exe`，绝不闪现 cmd 黑框。
- **支持 Orca 与 WSL 目录**：自动探测 `%USERPROFILE%\.codex`、`%APPDATA%\orca\...`、`%USERPROFILE%\.gemini\antigravity`，并可在设置中手动添加 `\\wsl$\...` 等自定义目录。
- **100% 本地只读**：使用内置 SQLite（`rusqlite` bundled）和 `ReadDirectoryChangesW` 文件监听，零云端上报。

## 本地开发与构建（Windows）

需要 **Node.js 20+**、**Rust stable** 与 **Windows 10/11（内置 WebView2）**：

```powershell
cd windows
npm install

# 开发模式运行
npm run tauri dev

# 运行 Rust 核心单元测试
cargo test --manifest-path src-tauri/Cargo.toml

# 打包 Windows 安装包（NSIS .exe + .msi）
npm run tauri build
```

## 命令行脱敏诊断

```powershell
.\agent-pulse-windows.exe --check
.\agent-pulse-windows.exe --check-codex
```
