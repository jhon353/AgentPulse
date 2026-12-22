# Agent Pulse

> 原生 macOS 顶部灵动刘海 + 桌面小组件 + 菜单栏，实时监控 **Codex（含 Orca / 自定义目录）** 与 **Antigravity** 的任务进度、待审批提醒与 5 小时/每周额度预测。

![macOS 14+](https://img.shields.io/badge/macOS-14.0%2B-000000?logo=apple)
![Swift 5.10+](https://img.shields.io/badge/Swift-5.10%2B-F05138?logo=swift&logoColor=white)
![Zero Dependencies](https://img.shields.io/badge/Dependencies-0-16A34A)
![100% Local](https://img.shields.io/badge/Privacy-100%25%20Local-2563EB)
![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)

多开几个 AI Coding Agent 后，最怕的不是跑得慢，而是：**任务早就在等你点“允许执行命令”你却没看见，或者不知不觉把 5 小时/每周额度刷爆。**

**Agent Pulse** 用纯 Swift + SwiftUI / AppKit 编写，零第三方依赖，常驻你的 MacBook 顶部刘海与菜单栏：一眼看清正在跑什么、谁在等你确认、以及当前额度按近期速度还能撑多久。

---

## 界面预览

### 顶部灵动刘海（收起 / 待审批弹窗 / 展开抽屉）

| 刘海静默态 | 待确认 / 待审批实时提醒 |
| :---: | :---: |
| ![刘海收起态](PreviewNotchClosed.png) | ![待审批提醒](PreviewNotchWaiting.png) |

| 灵动刘海展开抽屉 | 桌面小组件 / 菜单栏弹窗 |
| :---: | :---: |
| <img src="PreviewNotchOpen.png" width="360" alt="刘海展开态" /> | <img src="PreviewWidget.png" width="320" alt="桌面小组件" /> |

### 完整工作台面板

![完整面板预览](Preview.png)

> 也支持无刘海屏幕与外接显示器（自动贴顶展示，或按 `⌘N` 切换为悬浮迷你胶囊 / 桌面小组件）。

---

## 核心功能

- **多形态常驻视图**：MacBook 顶部灵动刘海、悬浮迷你胶囊（`⌘1`）、独立置顶桌面小组件（`⌘2`）、完整双栏工作台（`⌘3`），以及菜单栏实时状态（左键弹小组件，右键快捷设置）。
- **毫秒级本地任务感知（含 Orca 与自定义目录）**：基于 macOS `FSEvents` 实时监听本机 Codex（自动发现 `~/.codex`、Orca 运行时与多账号目录、`$CODEX_HOME`，并支持在设置中手动添加自定义 Codex 目录）与 Antigravity 会话日志，自动区分 **进行中 / 待确认 / 已完成 / 已中断**，并标注来源客户端（如 `Orca`）。
- **待审批 & 完成即时提醒**：当 Agent 等待你审批命令或完成本轮回复时，顶部灵动岛立刻滑出提示卡并支持系统通知 + 声音提醒；点击卡片或通知可一键跳回对应会话处理，也支持单条 `✓` 或「全部忽略」快速消除提示。
- **上下文压缩提醒（自定义阈值）**：仅在任务完成态、会话上下文占比达到阈值（默认 `70%`，可在设置中 `40%–90%` 自定义）且尚未刚压缩时，在卡片右侧 `2×2` 齐边区域展示环形占比与「压缩」按钮；点击自动复制 `/compact` 并弹出顶部悬浮提示（`⌘V 回车`），随后切回对应会话/窗口。
- **5 小时 / 每周额度预测与预警**：自动同步当前账号的剩余百分比和重置时间，按同一重置周期内的连续消费速度推算剩余可用时长；若预计在重置前耗尽，会提示预计提前耗尽的时长并建议切换轻量模型。
- **内置演示模式（`⌘D`）**：首次打开即使本机没有正在运行的任务，也可按 `⌘D` 体验完整任务流转与模拟完成动效，不污染任何真实记录。

---

## 极速安装（内测 / 普通用户）

> 系统要求：**macOS 14.0 (Sonoma) 及以上**（支持 Apple Silicon 与 Intel Mac）。
> 首次参加内测的群友也可看 1 分钟排障指南：👉 [内测上手与常见问题指南 (docs/BETA_GUIDE.md)](docs/BETA_GUIDE.md)

### 方式一：发给你的 AI Agent 自动安装（推荐，10 秒搞定）

如果你已经在用 Codex / Antigravity / Claude Code，直接复制下面这段话发给它即可全自动下载、安装、放行并启动：

```text
请帮我安装开源 macOS 应用 Agent Pulse（仓库：https://github.com/jhon353/AgentPulse）：
1. 从 GitHub Releases 最新版本下载 macos-universal.zip（如访问受限则 clone 仓库并运行 bash build.sh 从源码编译）；
2. 解压将 "Agent Pulse.app" 安装到 /Applications/，并执行 xattr -cr "/Applications/Agent Pulse.app" 解除未公证拦截；
3. 帮我打开应用，顺便检查一下本机 codex 和 agy CLI 是否就绪。
```

### 方式二：手动下载 DMG / ZIP 安装

1. 前往 [GitHub Releases](https://github.com/jhon353/AgentPulse/releases) 下载最新版的 `AgentPulse-v*-macos-universal.dmg`（推荐）或 `.zip`。
2. 双击打开 `.dmg`，将 **`Agent Pulse.app`** 拖入右侧的 **`Applications（应用程序）`** 文件夹。
3. 打开系统自带的 **「终端（Terminal）」**，执行下面这一行命令解除未公证拦截：
   ```bash
   xattr -cr "/Applications/Agent Pulse.app"
   ```
4. 在「应用程序」中双击打开 **Agent Pulse** 即可使用。

### ⚠️ 安装与使用注意事项（必看）

1. **提示“已损坏，无法打开”或“无法验证开发者”**：安装包本身没有损坏，是因为个人免费开源项目暂未购买 Apple Developer 公证证书，被 macOS Gatekeeper 拦截。把应用拖进「应用程序」后，执行上面的 `xattr -cr "/Applications/Agent Pulse.app"` 即可永久放行。
2. **务必拖进「应用程序（`/Applications`）」再打开**：请勿直接在挂载的 `.dmg` 镜像或「下载」目录中运行，否则「开机自动启动」无法正常注册。
3. **Antigravity 额度同步需本机自备 `agy` CLI**：开源安装包按合规要求**不内置** Google 私有二进制 `agy`。安装后 **Codex 额度/任务**与 **Antigravity 任务状态**均开箱即用；如需同步 Antigravity 5 小时/每周百分比额度，请确保本机已安装并登录官方 `agy`（`>= 1.5.22`）且位于 `~/.local/bin/agy` 等标准路径（若装在其他位置，可执行 `mkdir -p ~/.local/bin && ln -sf <你的agy路径> ~/.local/bin/agy`）。
4. **通知与开机自启权限**：
   - 在菜单栏图标上 **右键**（或按 `⌘,`）可按需开启「开机自动启动」、「隐藏 Dock 图标」与「完成与待确认提醒」；
   - 若系统提示需批准登录项，请前往「系统设置 → 通用 → 登录项」允许 **Agent Pulse**。
5. **一键脱敏自检（排查额度不显示）**：如果装完后某个工具的额度没出来，可在终端运行以下命令查看原因（不会输出任何对话内容或 Token）：
   ```bash
   "/Applications/Agent Pulse.app/Contents/MacOS/AgentPulse" --check
   ```
6. **升级与卸载**：
   - **升级**：退出旧版后用新版 `.app` 直接覆盖 `/Applications/Agent Pulse.app` 即可，历史采样数据与偏好设置会自动保留。
   - **卸载**：退出应用后将 `/Applications/Agent Pulse.app` 移到废纸篓即可；如需同时清除本地采样缓存与偏好，再执行：
     ```bash
     rm -rf "$HOME/Library/Application Support/AgentPulse" && defaults delete local.agentpulse.monitor 2>/dev/null || true
     ```

---

## 额度同步前置条件

**任务状态监听开箱即用**（只要你本机使用过 Codex 或 Antigravity，应用会自动读取本地会话记录）。如需自动同步 **5 小时 / 每周剩余额度百分比**，请确保满足对应 CLI 前置条件：

### 1. Codex / Orca 会话与额度同步

- **开箱自动识别 Orca 与多目录**：无需手动配置，自动扫描 `~/.codex`、`$CODEX_HOME` 以及 Orca 的 `~/Library/Application Support/orca/codex-runtime-home/home`、`codex-accounts/*/home` 与 `~/.local/share/orca/codex-accounts/*/home`；若使用其他自定义 `CODEX_HOME` 封装工具，可在「连接与提醒（`⌘,`）」中点击 **「+ 添加目录」** 补充监听。
- **点击跳转**：Codex 官方桌面端任务支持一键直达对应会话；Orca 任务自动标记 `Orca` 标签并支持一键拉起切换到 Orca 窗口。
- **额度同步**：本机已安装并登录 [Codex CLI](https://developers.openai.com/codex/app-server/)、Codex Desktop 或 ChatGPT Desktop 时，应用会自动调用官方 `codex app-server --stdio` 的只读接口 `account/rateLimits/read` 获取当前主账号的额度窗口（每 2 分钟同步一次）；若仅使用 Orca 独立目录而未登录 `~/.codex`，应用会以纯只读方式从当前最活跃扩展目录的会话日志估算额度，绝不触碰或争抢 Orca 进程锁。
- 切换 Codex 账号时会自动清空旧读数，不同账号与套餐的预测历史按加盐哈希严格隔离，主账号与 Orca 扩展目录的额度样本严格隔离不混算。

### 2. Antigravity 额度同步

- 任务状态直接读取 `~/.gemini/antigravity/conversation_summaries.db` 与会话 transcript，无需额外配置。
- 如需**自动同步百分比额度**，请安装并登录 Google 官方 [Antigravity CLI (`agy`)](https://antigravity.google/docs/getting-started/?tab=cli) **1.5.22 或更高版本**，并确保 `agy` 位于以下常见路径之一：
  - `~/.local/bin/agy`
  - `~/.gemini/bin/agy`
  - `~/.agy/bin/agy`
  - `/opt/homebrew/bin/agy` 或 `/usr/local/bin/agy`
- 可在终端运行以下命令快速验证 `agy` 是否就绪：
  ```bash
  agy --version
  agy usage --json
  ```
- 如果暂未安装 `agy`（或想离线使用），也可在设置中关闭 agy 自动采样，通过面板底部的 **「记录额度」** 手动录入剩余比例和重置时间。

> 注：Antigravity 返回的 `Gemini` / `Claude / GPT` 等分组为 Google 官方额度模型组名称，本应用未单独接入 Claude Code。

---

## 常用快捷键

| 快捷键 | 功能 |
| :--- | :--- |
| `⌘1` | 收起到顶部灵动刘海 / 悬浮迷你胶囊 |
| `⌘2` | 打开独立桌面小组件 |
| `⌘3` | 打开完整双栏面板 |
| `⌘\` | 在桌面小组件与完整面板之间切换 |
| `⌘N` | 开关 MacBook 顶部灵动刘海 |
| `⌘D` | 切换演示模式（随时体验真实动效） |
| `⌘R` | 立即刷新会话与额度 |
| `⌘F` | 在完整面板中搜索任务 |
| `⌘,` | 打开「连接与提醒」设置 |
| `⌘Q` | 退出应用（仅关闭窗口时应用会在菜单栏与刘海后台运行） |

---

## 隐私与安全声明

Agent Pulse 坚持 **100% 本地只读、零云端遥测**：

1. **绝不上传任何对话内容**：所有会话标题、摘要、项目路径仅在内存中读取与展示，无任何远程统计、上报或后端服务器。
2. **绝不读取或保存 Auth Token**：应用不解析 `~/.codex/auth.json` 内容（仅 `stat` 文件修改时间与 inode 以感知切换登录），也不接触 Google OAuth 凭证；所有额度查询完全交由你本机已登录的官方 `codex` / `agy` CLI 完成。
3. **最小化本地持久化**：
   - Antigravity 额度采样历史仅保留近 7 天，保存于本机 `~/Library/Application Support/AgentPulse/agy.json`（目录权限 `0700`）；
   - 应用偏好设置、手动额度记录与 Codex 账号隔离历史保存在本机 `UserDefaults`（Codex 账号 ID 仅经 `SHA-256` 哈希后作为分组键，不落盘原始账号标识）；
   - 演示模式数据完全隔离，不写入任何真实文件。
4. **完全透明可审计**：零第三方 Swift Package 依赖，全部源码均在 `Sources/` 下，欢迎随时查阅或自行从源码编译。

---

## 从源码构建与打包分发

需要 **macOS 14+** 和 **Xcode / Swift 5.10+**，无需安装任何第三方依赖。

### 1. 运行单元测试

```bash
swift test
```

### 2. 编译本地 `.app`

```bash
bash build.sh
# 默认产物：./dist/Agent Pulse.app
```

支持通过环境变量自定义构建行为：

| 环境变量 | 默认值 | 说明 |
| :--- | :--- | :--- |
| `OUTPUT_DIR` | `./dist` | 指定 `.app` 输出目录 |
| `BUILD_UNIVERSAL` | `0` | 设为 `1` 构建 `arm64 + x86_64` 通用二进制 |
| `APP_VERSION` | 读取 `Info.plist` | 覆盖产物版本号（不修改源码 `Info.plist`） |
| `SCRATCH_PATH` | `.build` | 指定独立的 SwiftPM 构建缓存目录 |
| `SIGN_IDENTITY` | `-`（本机临时签名） | 指定 Apple Developer ID 签名证书名称 |

### 3. 一键打包发布版（DMG + ZIP + SHA256 + 内测群公告）

```bash
# 本机架构打包
bash scripts/package-release.sh

# 打包通用二进制（Apple Silicon + Intel），可直接发内测群或上传 GitHub Release
bash scripts/package-release.sh --universal --version 0.1.0
```

脚本会自动生成：
- `dist/AgentPulse-v<ver>-macos-<arch>.dmg`（内置 `/Applications` 快捷拖放链接与首次打开必读说明）
- `dist/AgentPulse-v<ver>-macos-<arch>.zip`
- `dist/*.sha256` 与 `dist/SHA256SUMS.txt`
- 终端自动输出一段可直接复制到微信 / 飞书内测群的 **发版公告文案**。

### 4. 命令行脱敏诊断

无需打开界面即可排查本机 Codex / Antigravity 数据源连通性（**不会打印任何对话正文或账号明文**）：

```bash
# 仅检查 Codex CLI 额度同步
"./dist/Agent Pulse.app/Contents/MacOS/AgentPulse" --check-codex

# 全面检查 Codex + Antigravity 会话数与 agy 额度采样
"./dist/Agent Pulse.app/Contents/MacOS/AgentPulse" --check
```

---

## 参与贡献

欢迎通过 [GitHub Issues](https://github.com/jhon353/AgentPulse/issues) 提交 Bug 反馈、功能建议，或直接发起 Pull Request！

- 提交代码前请确保 `swift test` 全部通过；
- 请勿在提交中包含个人路径、账号凭证或第三方私有二进制（如 `.tools/agy`）；
- 如果反馈额度同步或状态识别问题，欢迎附上 `--check` 的脱敏输出与 macOS 版本号。

---

## License

本项目采用 [MIT License](LICENSE) 开源。
