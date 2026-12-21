# Agent Pulse 内测上手指南（1 分钟版）

欢迎参与 **Agent Pulse** 内测！这份文档专门帮你解决「下载完打不开」「额度怎么同步」「遇到问题怎么反馈」这三个最高频问题。

---

## 1 分钟完成安装

### 第 1 步：把应用拖进「应用程序」

- 如果你下载的是 **`.dmg`**：双击打开后，把左边的 **`Agent Pulse.app`** 拖到右边的 **`Applications`** 文件夹里。
- 如果你下载的是 **`.zip`**：双击解压出 **`Agent Pulse.app`**，然后手动拖进 **`应用程序（Applications）`** 文件夹。

> 建议一定要放到「应用程序」文件夹里，否则「开机自动启动」功能会被 macOS 拦截。

### 第 2 步：首次打开放行（解决“已损坏 / 无法验证开发者”）

由于目前是免费开源内测版，暂未购买每年 $99 的 Apple Developer 公证服务，macOS 会在从微信/飞书/浏览器下载的应用上自动贴一个 `quarantine` 隔离标签，导致双击时弹窗提示 **“Agent Pulse 已损坏，无法打开”** 或 **“无法验证开发者”**。

**最省心的一步解决方法**：
1. 打开 macOS 自带的 **「终端（Terminal）」**（按 `⌘ + 空格` 搜 `Terminal` 回车）。
2. 完整复制下面这行命令，粘贴到终端里并按回车：

```bash
xattr -cr "/Applications/Agent Pulse.app"
```

3. 执行完没有报错（终端静默返回下一行）就代表成功了！现在回到「应用程序」双击 **Agent Pulse** 即可丝滑打开。

<details>
<summary>备选：图形界面放行方式（仅限提示“无法验证开发者”时）</summary>

1. 先双击尝试打开一次，弹窗点「完成 / 取消」。
2. 打开 **系统设置 → 隐私与安全性**，滑到最底部会看到 *“已阻止使用 Agent Pulse”*，点击 **「仍要打开」** 并输入开机密码。
3. 若系统提示的是 **“已损坏”**（macOS Sequoia 常见），请直接使用上面的 `xattr -cr` 命令，1 秒搞定。

</details>

### 第 3 步：10 秒体验所有亮点

1. 打开后，MacBook 顶部刘海左右会出现状态胶囊（鼠标移上去就会丝滑展开抽屉）；屏幕右上角菜单栏也会常驻图标。
2. 如果你此刻本机没有正在跑的 AI 任务，按 **`⌘D`** 可以立刻开启 **演示模式**，体验任务进行中、模拟完成、灵动岛弹窗和额度预警。再按一次 `⌘D` 切回本机真实数据。
3. 右键菜单栏图标（或按 **`⌘,`**）可以：
   - 开启 **开机自动启动**
   - 开启 **隐藏 Dock 图标（仅菜单栏与刘海）**
   - 开启 **完成与待确认提醒（系统通知 + 声音）**

---

## Codex & Antigravity 同步自检清单

| 能力 | Codex | Antigravity |
| :--- | :--- | :--- |
| **实时任务状态 / 待确认提醒** | 开箱即用（自动读取 `~/.codex/sessions`） | 开箱即用（自动读取 `~/.gemini/antigravity/`） |
| **5 小时 / 每周百分比额度** | 本机登录 Codex CLI / App 即可自动同步 | 需本机安装并登录官方 `agy` CLI（**>= 1.5.22**） |

### 如何确认自己的 `agy` CLI 已就绪？（Antigravity 用户）

打开终端运行：

```bash
which agy && agy --version && agy usage --json
```

- 如果提示 `command not found`，请按 Google 官方文档安装并登录 Antigravity CLI：[Antigravity CLI Getting Started](https://antigravity.google/docs/getting-started/?tab=cli)。
- 确保 `agy` 位于 `~/.local/bin/agy`、`~/.gemini/bin/agy`、`~/.agy/bin/agy`、`/opt/homebrew/bin/agy` 或 `/usr/local/bin/agy` 之一，版本号 **>= 1.5.22**。
- 如果 `agy usage --json` 能正常返回 JSON，回到 Agent Pulse 按 **`⌘R`** 立即刷新即可看到额度。

> 不想装 `agy` 也没关系：可以在设置（`⌘,`）里关闭「通过 agy 获取额度」，然后在面板里点击「记录额度」手动记一笔，依然能做消耗预测。

---

## 常见问题 FAQ

### Q1：真的安全吗？会不会偷看我的代码或登录 Token？
完全不会：
- **100% 本地只读**：不连接任何开发者自己的服务器，不上传对话、代码或路径。
- **不读取 Token**：不打开你的登录凭证文件，所有额度查询直接调用你本机已登录的官方 `codex` / `agy` CLI。
- **全量开源**：零第三方依赖，源码全部公开可查。

### Q2：我的 Mac 没有刘海（或正在用外接显示器），能用吗？
完全支持！
- 在无刘海屏幕或外接显示器上，灵动岛会自动贴合屏幕顶部居中展示；
- 如果你更喜欢桌面浮窗，可以按 **`⌘N`** 关闭顶部刘海，按 **`⌘1`** 切换为可随意拖动的悬浮迷你胶囊，或按 **`⌘2`** 使用独立桌面小组件。

### Q3：为什么刚安装完，额度下面显示“采样中”？
计算「预计还能用多久」需要观察同一重置周期内的消耗速度。刚打开应用的前几次采样还在积累样本，正常使用一小段时间后就会自动给出可用时长估算；你也可以点击额度旁的 **`ⓘ`** 查看当前已采集到的样本和预测依据。

### Q4：怎么升级到新版本内测包？
直接退出旧版（`⌘Q`），把新版 `Agent Pulse.app` 拖入「应用程序」选择 **替换**，再执行一次 `xattr -cr "/Applications/Agent Pulse.app"` 即可。你的历史采样记录和偏好设置会自动保留。

### Q5：怎么彻底卸载与清理本机数据？
在终端依次执行即可清理干净：

```bash
rm -rf "/Applications/Agent Pulse.app"
rm -rf "$HOME/Library/Application Support/AgentPulse"
defaults delete local.agentpulse.monitor 2>/dev/null || true
```

---

## 遇到 Bug 怎么反馈最快？

在微信 / 飞书内测群（或 [GitHub Issues](https://github.com/jhon353/AgentPulse/issues)）反馈时，带上这 3 条信息能帮我们秒定位：
1. **现象描述 + 截图**（比如卡在什么状态、哪里的数字不对）；
2. **你的 macOS 版本和芯片**（例如 macOS 15.3 / M3 Pro）；
3. **脱敏自检输出**（在终端跑下面这行命令，它**不会输出任何对话标题或账号隐私**，可以放心直接发群里）：

```bash
"/Applications/Agent Pulse.app/Contents/MacOS/AgentPulse" --check
```

感谢每一位内测群友的试用和建议！🙌
