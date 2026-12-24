# AgentDeck

面向 macOS 的本地多端 AI 编程会话状态面板与灯光提醒工具。开箱即用，支持在菜单栏、桌面面板和 MelGeek MADE90 键盘上实时查看多个 AI 会话的工作、审批、完成与异常状态。

## Write for Agent（让 AI 一键安装与接入）

> **Write for Agent**：直接复制下方 Prompt 发给你的本地 AI 助手（Claude Code、Codex、Cursor、Antigravity 等），即可自动下载校验最新 Release、安装 `/Applications/AgentDeck.app` 并安全接入本机已安装的 AI Agent。

````markdown
请帮我在这台 Mac 上安装并接入 AgentDeck（仓库：https://github.com/TsichiChang/agent-deck）。请严格按以下步骤执行，不要手工覆盖我原有的 Agent 配置文件：

1. **下载并校验最新 Release**
   - 检查本机系统（要求 macOS 14+）和芯片架构（`uname -m`）。
   - 请求 `https://api.github.com/repos/TsichiChang/agent-deck/releases/latest`，获取适配当前架构的 `.zip` 安装包和 `SHA256SUMS.txt`。
   - 下载到临时目录，用 `shasum -a 256` 核对压缩包哈希与 `SHA256SUMS.txt` 一致后再继续（不一致立即中止）。

2. **安装并启动 `/Applications/AgentDeck.app`**
   - 用 `ditto -x -k` 解压，校验内部 `AgentDeck.app` 的 `codesign --verify --deep --strict`。
   - 如果已有 AgentDeck 在运行，先用 `osascript -e 'tell application "AgentDeck" to quit'` 优雅退出，等待进程结束后再替换到 `/Applications/AgentDeck.app`。
   - 执行 `open -a /Applications/AgentDeck.app` 启动应用，等待约 2~3 秒，确认内置运行时已同步到：
     - `NODE="$HOME/Library/Application Support/AgentDeck/agent-monitor/runtime/bin/node"`
     - `HOST="$HOME/Library/Application Support/AgentDeck/agent-monitor/agentdeck-monitor-host.mjs"`

3. **使用官方 `setup-rpc` 检测并接入本机 AI Agent（带自动备份与冲突保护）**
   - 先只读检测本机已安装哪些 Agent（`claude`、`codex`、`agy`、`pi`、`dsh`、`dsh-desktop`）：
     ```sh
     printf '%s\n' '{"action":"inspect"}' | "$NODE" "$HOST" setup-rpc
     ```
   - 对本机存在且尚未接入的工具，运行 `planSetup` 预览将要修改的文件（不要直接手改 `~/.claude/settings.json`、`~/.codex/hooks.json` 或 `~/.dsh/...`）：
     ```sh
     printf '%s\n' '{"action":"planSetup","harnesses":["<检测到的工具ID>"]}' | "$NODE" "$HOST" setup-rpc
     ```
   - 将检测结果、拟修改文件路径及是否存在冲突展示给我确认；待我确认后，再执行 `{"action":"applySetup","harnesses":[...]}` 完成只读 Hook/插件接入。

4. **检查硬件与运行状态（可选）**
   - 核对 `AgentDeck` 主进程与内置 `agentdeck-monitor-host.mjs` 守护进程正常运行。
   - 如检测到我连接了 MelGeek MADE90 键盘（有线 USB 或 2.4G 普通模式），可运行只读诊断 `/Applications/AgentDeck.app/Contents/MacOS/AgentDeck --made90-doctor` 检查识别状态。

5. **最后给我一份简短汇总**
   - 安装的版本号、已接入的 Agent 列表、自动备份目录路径；
   - 提醒我哪些客户端需要重启生效（例如 DSH Web 需重启 `dsh web` 且无需再带 `--patch`，DSH Desktop 需完全退出重开），以及在哪里开启「设置 → Mac 顶部灯带」或「设置 → MADE90 灯光」。
````

## 1. 下载与安装

1. 前往 [GitHub Releases](https://github.com/TsichiChang/agent-deck/releases/latest) 下载最新的 `AgentDeck-v*-macos-arm64.zip`（要求 macOS 14+）。
2. 解压后将 `AgentDeck.app` 拖入 **「应用程序」（`/Applications`）** 目录并打开。
   - 应用内已自包含运行环境，无需额外安装 Node.js 或硬件驱动。
3. **自动更新**：AgentDeck 默认会定期检查 GitHub Releases 新版本并在有更新时提醒；也可随时在菜单栏右键点击 **「检查更新…」**，或打开 **「设置 → 通用与菜单栏 → 软件更新」** 一键下载校验并自动替换重启。

## 2. 接入 AI Agent

打开 AgentDeck，进入 **「设置 → 接入 Agent」**，点击对应工具旁的 **「接入」** 即可。接入前支持预览改动并自动备份原配置文件，随时可以一键移除。

- **Claude Code / Codex / Antigravity / Pi**：点击「接入」写入只读 Hook 或扩展后即生效，可准确捕获每轮等待输入、完成与异常状态。
- **DeepSeek Harness（Web / Desktop）**：Web 与 Desktop 分开管理。
  - **DSH Web**：接入后重启一次服务，后续直接运行 `dsh web` 即可自动加载（无需手动加 `--patch`）。
  - **DSH Desktop**：接入后完全退出并重新打开桌面端生效。
- **T3 Code**：自动探测本机 T3 安装，无需手动配置。支持直接跳回对应会话或分支线程；在 T3 中查看已完成的会话后，AgentDeck 会自动消除「待验收」提醒。

> **权限说明**：AgentDeck 不需要「输入监控」权限。仅当你启用系统通知或使用全局快捷键切换 T3 侧边栏（`⌘1–9`）时，才会在「设置 → 权限与安全」按需引导开启对应权限。

## 3. 接入 MADE90 与修改灯光

### 连接 MADE90 键盘

1. 使用 **有线 USB** 或 **2.4G 无线接收器** 连接 MelGeek MADE90，键盘保持日常 **普通模式** 即可（蓝牙模式不支持原始 HID 灯控；与 HIVE 及日常打字无冲突）。
2. 打开 AgentDeck 主窗口切到 **「灯光」** 页，开启 **「同步到键盘」**（或在 **「设置 → MADE90 灯光」** 中开启 **「同步到 MADE90 键盘」**）。
3. 退出 AgentDeck 或关闭同步时，键盘会自动恢复原厂灯效。

### 自定义灯效、优先级与单键状态灯

- **预设与颜色动效**：在 **「灯光」** 页可切换「默认 / 静谧专注 / 极简纯色」预设，自由调整各状态（异常、等待输入、待验收、工作中、空闲）的颜色、亮度与动效。
- **调整状态优先级**：在 **「灯光」** 页直接拖拽状态排序（默认顺序：**异常 > 等待输入 > 待验收 > 工作中 > 空闲**）。
- **97 键单键状态灯**：
  1. 在 **「设置 → MADE90 灯光」** 开启 **「用按键显示状态」**，并设置其余按键的静默底色。
  2. 在 **「设置 → 快捷键与通知」** 为「下一条待处理」录制快捷键，或在 **「设置 → 工作区与快捷入口」** 为常用工作区/会话绑定快捷键，对应按键即会随状态变色。
  3. 如果你在 MelGeek HIVE 中把按键改成了 `F13–F20`，在绑定处手动指定对应物理指示键即可。更多细节见 [`docs/made90-hardware-setup.md`](docs/made90-hardware-setup.md)。
- **Mac 屏幕顶部灯带（独立于键盘）**：在 **「设置 → Mac 顶部灯带」** 中可独立开启并自定义屏幕菜单栏后方的状态灯带、颜色、亮度、动效与状态优先级，无需外接键盘，也不受 MADE90 灯光设置影响。

## 许可证

MIT License，详见 [LICENSE](LICENSE)。
