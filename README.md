# AgentDeck

面向 macOS 本地多端 AI 编程会话的原生状态总控台与实体硬件反馈面板。开箱即用，无需厂商私有驱动、HID 特权签名、「输入监控」权限、AppleScript UI 注入或任何云端账号与 API Key。

领域词汇规范见 [`GLOSSARY.md`](GLOSSARY.md)，核心架构决策见 [`docs/adr/`](docs/adr/)（[ADR 0001](docs/adr/0001-drop-codex-hid-for-raw-lighting-and-global-hotkeys.md) · [ADR 0002](docs/adr/0002-delegate-observation-to-agent-monitor-and-route-by-host.md) · [ADR 0003](docs/adr/0003-extract-made90-raw-lighting-as-standalone-package.md) · [ADR 0004](docs/adr/0004-replace-six-slot-paging-with-attention-queue-anchors-and-layered-surfaces.md)）。

## 核心特性

- **通过内置的 `agent-monitor` 观察本机会话**
  - 支持 Claude Code、Codex、Antigravity、Pi 和 [DeepSeek Harness Web 与 Desktop](#接入-dsh-web-与-desktop)。控制台根据收到的会话生成筛选项。符合协议的新工具即使还没有显示名，也能以原始标识出现在列表和待处理队列中。
  - 监控层汇总子代理和待处理请求，统一输出 `idle`、`working`、`waiting_input`、`finished`、`error`、`stale` 六种状态。
  - `AgentDeck.app` 内嵌自包含 Node 运行时（`>= 22.5`）与 `agent-monitor` 守护服务，在全新 macOS 机器上直接运行。可在「设置 → 接入 Agent」检查接入状态、预览改动或移除接入配置。写入前自动备份原文件。
- **跨宿主公开接口精准路由（Host Routing）与可选 T3 Host Action**：
  - 解耦底层 **Harness** 与外层会话宿主（**Host**），仅通过各宿主官方公开 CLI 与 URL Scheme 静默聚焦到具体会话窗口/分屏（零 AppleScript）：支持 **T3 Code**（`t3code://` / `t3 app`）、**Codex Desktop**（`codex app`）、**tmux**、**cmux**、**WezTerm**、**kitty**、**VS Code**、**Cursor** 与 **Zed**；无公开定向接口的终端（Terminal.app / iTerm2 / Ghostty / Warp）诚实降级为仅状态展示。
  - 自动探测本机 T3 Code 安装（可手动开关）：仅关联活跃（未归档/未删除）的 T3 线程身份，绝不覆盖 `agent-monitor` 规范六态；当启用 T3 集成且会话宿主为 T3 时，渐进式呈现经 `CommandGate` 一次性目标确认的预设动作（**Host Action**：`t3 thread send` / `t3 thread start`）与免确认工作区打开（`t3 app <workspace>`）。
- **分层 `DisplaySurface` 投影与 MADE90 `0xFF60` 双区光学反馈**：
  - `DeckStore` 将全量活跃 **Session**、按紧迫度排序的 **Attention Queue**、单一全局最高优灯箱状态与按键指示色统一封装为 `DeckSurfaceSnapshot`，同步广播至所有图形与硬件 **Display Surface**。
  - **菜单栏和浮窗**支持光点、计数和[顶部灯带](#在菜单栏后方显示会话灯光)。点击图标可查看所有活跃会话，待处理会话排在前面。
  - **MelGeek MADE90 实体灯光（[`swift-melgeek-made90`](https://github.com/TsichiChang/swift-melgeek-made90) / `Made90Lighting` `0xFF60` Raw HID）**：键盘全程保持日常**普通模式**（兼容有线 USB 与 2.4G 无线接收器，零「输入监控」权限，与 ChatGPT / Codex 桌面端及 HIVE 无冲突共存）。默认以顶部 **201 颗氛围光幕**呈现单一全局最高优状态动效；同时支持按需开启 **97 键矩阵状态灯模式**（仅点亮已绑定的功能指示键，其余按键铺设可配置的静默底色，支持关闭或空闲时独立熄灭顶部灯箱），关闭硬件灯控时发送 `0x85(0)` 交还键盘原厂灯效。退出应用时最多同步等待 400 毫秒。
- **零预占自由录制全局快捷键、`Attention Queue`、`0…N` 空间锚点（Anchor）与速切浮窗（Quick Switcher）**：
  - 默认零预占任何固定全局组合键。支持在设置中自由录制修饰组合键（如 `⌥Space`）或免权限单键（macOS Carbon 原生支持 `F13–F20` 单键；经键位重映射至 `<= 0x7E` 有效虚拟键码的 `F21–F24` 亦兼容），具备应用内去重、系统符号热键预检与 Carbon 注册错误回退三层冲突校验，录制期间自动挂起已激活热键。
  - **Attention Queue 下一待处理热键**：无需打开 AgentDeck 主窗口，后台静默秒跳至最紧迫会话宿主，连续按下在多项待处理间确定性轮转。
  - **`0…N` 空间锚点（Anchor）**：绑定恒定工作区目录或钉住会话，有活跃会话时按紧迫度静默跳转，空工作区免确认直达宿主新建界面，并可联动 MADE90 97 键物理指示灯（支持单键自动推断、「不点亮」显式关闭与 HIVE 物理键位指定）。
  - **速切浮窗（Quick Switcher）与 T3 `⌘1–9` 转发**：非抢焦 Spotlight 风格键盘检索浮窗（`↑↓` / `⇥` 切换未绑 Anchor / `↩` 静默跳转 / `Esc` 收起），以及启用 T3 时的 `⌘1–9` 侧边栏全局快切转发（仅在同时启用 T3 且绑定了 `⌘1–9` 快切时才按需提示「辅助功能」权限）。

## 本地构建与运行

要求 macOS 14+、Swift 6 工具链（Xcode 或 Command Line Tools）以及构建机本地 Node.js `>= 22.5`（`build.sh` 会自动校验并将仅链接 Apple 系统框架的 `node` 运行时内嵌签名至 `dist/AgentDeck.app/Contents/Resources/agent-monitor/runtime/bin/node`）。

```sh
./build.sh
open dist/AgentDeck.app
```

也可指定初始项目目录启动 GUI：

```sh
open -a "$PWD/dist/AgentDeck.app" --args --project /path/to/workspace
```

### 发布新版与 GitHub Releases 自动更新

发布新版本可直接运行本地一键发布脚本（会自动运行测试、更新 `Info.plist` 版本号、用本机签名证书构建并打包 `.zip` 与 `SHA256SUMS.txt`、打 tag 推送并创建 GitHub Release）：

```sh
# 本地签名构建、推送 tag、发布 GitHub Release，并同步更新本机 /Applications/AgentDeck.app
./scripts/release.sh v0.2.0 --install

# 仅本地试构建与打包校验（不提交、不推送、不发布）
./scripts/release.sh v0.2.0 --dry-run
```

也可在 GitHub Actions 中手动触发 [`.github/workflows/release.yml`](.github/workflows/release.yml)（`workflow_dispatch`）构建并发布 macOS Release。

应用内置基于 GitHub Releases 的自动更新（[`AppUpdater.swift`](Sources/AgentDeckCore/AppUpdater.swift)）：

- 默认开启后台定期检查，也可从菜单栏右键「检查更新…」或「设置 → 通用与菜单栏 → 软件更新」手动检查。
- 仅信任 GitHub 官方域名（HTTPS）下载安装包，严格校验 `SHA256SUMS.txt`（或 GitHub Release Asset SHA-256 摘要）、解压后的 `CFBundleIdentifier`、版本号与 `codesign --verify --deep --strict`。
- 更新安装前会正常退出当前进程（确保 MADE90 释放灯光控制权、内置监控退出），原子替换 `.app` 包（失败自动回滚）并重新启动新版本。

### 接入 DSH Web 与 Desktop

打开「设置 → 接入 Agent」，在需要的客户端旁点「接入」。两端可以分别预览、接入、更新和移除。

- **DeepSeek Harness Web** 在下次运行 `dsh web` 时生效。已启动的服务请重启一次，去掉之前用于加载监控插件的 `--patch`。
- **DeepSeek Harness Desktop** 在完全退出并重新打开应用后生效，无需安装命令行工具。

AgentDeck 只在所选客户端的配置中登记只读插件，写入前备份已有文件。控制台按端筛选会话，审批和提问仍在 DSH 处理。详见[接入和卸载说明](docs/dsh-integration-research.md)。

### 在菜单栏后方显示会话灯光

打开「设置 → 通用与菜单栏 → 菜单栏样式」，选择「顶部灯带」。无需连接键盘，关闭控制台后灯带也会继续工作。切换到其他样式即可关闭灯带。

多屏使用时，开启 macOS「显示器具有单独的空间」后，每块保留菜单栏的屏幕都会显示相同的会话状态。关闭这项系统设置后，灯带只显示在主屏。连接或移除显示器、切换主屏时，AgentDeck 会自动调整灯带位置。

灯带和图标旁的数字表示同一组会话。默认按异常（红）、等待输入（黄）、工作中（蓝）、待验收（绿）的顺序显示。例如，两个会话在工作、三个待验收时，菜单栏显示蓝光和数字 2。只有空闲或状态未知的会话时，灯带熄灭。

点击「调整灯效」可修改颜色、亮度和动效。菜单栏与键盘共用这些设置，键盘上的状态排序不会改变菜单栏的优先级。开启 macOS「减少动态效果」后灯光保持静止。开启「降低透明度」或关闭对应灯效时，菜单栏改用光点和计数。

### 查看待验收的结果

「待验收」表示本轮任务已经完成，结果还没看过。它不会自动超时。在 AgentDeck 中点开会话，或在本轮完成后直接查看对应的 T3 线程，会话就会变为「已完成」，同时移出待处理列表。

启用 T3 集成后，AgentDeck 会比对本机 T3 记录的线程访问时间和本轮完成时间，不会修改 T3 数据。有待验收的 T3 会话时，每秒检查一次数据是否变化。只在任务运行期间看过线程，结果仍会显示「待验收」。在 T3 查看线程不会解除「等待输入」或清除异常。

原会话和每条分支分别记录已读状态。在快速切换中搜索「分支」可查找分支会话。

- T3 会显示分支的直接来源。从 AgentDeck 跳转会打开当前分支。在 T3 打开分支，只清除该分支及其子代理已完成的提醒，不影响原会话和其他分支。
- DSH Web 和 Desktop 分别记录提醒。继承的历史不会触发新的完成提醒。DSH 未提供来源 ID 时只显示「分支」。DSH 确认当前轮次已读后，AgentDeck 会清除对应的完成提醒。旧版 DSH 没有提供已读接口时，仍可在 AgentDeck 中点开会话清除提醒。

AgentDeck 在本机保存每个会话最近一次已读的状态、时间和轮次，不保存回复正文。重启后，同一轮结果继续保持已读。下一轮完成后会重新判断。

### MelGeek MADE90 硬件设置指南

1. 使用有线 USB 或 2.4G 无线接收器连接 MADE90，保持键盘**普通模式**（蓝牙 BLE 仅暴露标准键盘 HID，不暴露 `0xFF60` Raw HID 灯控集合）。
2. 在「灯光」页开启「同步到键盘」，或在「设置 → 键盘灯光」开启「同步会话灯效」。如需用单个按键显示状态，再开启「用按键显示状态」。
3. 在「设置 → 快捷键与通知」为「下一条待处理」录制快捷键，或在「设置 → 工作区与快捷入口」为常用工作区和会话绑定快捷键。如果在 MelGeek HIVE 中把按键改成了 `F13–F20`，请手动选择对应的指示键。详见 [`docs/made90-hardware-setup.md`](docs/made90-hardware-setup.md)。

## 验证与命令行诊断

```sh
# 运行 Swift 测试和 agent-monitor 的 Node 集成测试
./test.sh

# 单独检查守护进程、CLI 扫描、慢速读取和父进程退出
node --test Tests/AgentMonitorTests/*.test.mjs

# 用 160 个会话、64 个项目和 12 个 Anchor 回放 30 次更新，输出主线程耗时中位数
swift test -c release --filter ProjectionPerformanceTests

# 只读列出当前 macOS 可见的 HID 接口元数据（0 设备打开）
./dist/AgentDeck.app/Contents/MacOS/AgentDeck --list-hid

# 只读检查 MADE90 0xFF60 Raw HID 候选接口与匹配结果（0 设备打开）
./dist/AgentDeck.app/Contents/MacOS/AgentDeck --made90-doctor

# 独立验证顶部 201 颗氛围光幕四态动效、固件 CRC ACK 与退出释放
./dist/AgentDeck.app/Contents/MacOS/AgentDeck --made90-ambient-check --seconds 4
```

### 同步内置 agent-monitor

[agent-monitor](https://github.com/TsichiChang/agent-monitor) 是独立仓库。Agent Deck 直接跟踪 [`Vendor/agent-monitor/`](Vendor/agent-monitor/) 下的源码副本，构建时把它打进应用。两个仓库的提交和推送互相独立。

内置监控基于上游 [`c1e012b`](https://github.com/TsichiChang/agent-monitor/commit/c1e012bc21a38e277ce3d26734f6ec58e04db5ab)（`src/`、`bin/`、`schemas/` 与上游零差异）。修改通用逻辑时，在独立仓库运行 `npm test`，镜像同步后在 Agent Deck 运行 `./test.sh`，仅保留 Agent Deck 的 `agentdeck-*.mjs` 宿主入口。

### 核对 T3 的工作状态

Agent Deck 通过原生会话编号关联 T3 线程，工作状态由内置监控提供。T3 线程列表可能包含已结束的任务，子代理的工作状态会汇总到所属会话。

- Codex 可能先取得写锁，再把线程写入索引。部分线程还没有索引时，监控会先显示已经读到的会话，并继续重试。
- T3 使用独立的 Antigravity 配置目录。[`agentdeck-t3-agy.mjs`](Vendor/agent-monitor/agentdeck-t3-agy.mjs) 检查同一个 Antigravity 进程是否同时打开索引和会话数据库，再读取原生状态。普通 `agy` 客户端仍按自己的活跃列表扫描。

### 联调本地 Made90Lighting

默认构建使用 `Package.resolved` 锁定的远端版本。两个仓库在同一目录下时，可用 SwiftPM 的编辑模式临时切到本地源代码。下列命令在 Agent Deck 仓库根目录运行。

```sh
swift test --package-path ../swift-melgeek-made90
swift package resolve
swift package edit swift-melgeek-made90 --path "$(cd ../swift-melgeek-made90 && pwd)"
./test.sh
./build.sh
swift package unedit swift-melgeek-made90
```

编辑模式会在 `Packages/` 下创建指向本地仓库的链接，并可能暂时移除依赖锁文件。结束联调后运行 `unedit`，用 `git diff -- Package.resolved` 检查依赖版本。键盘测试通过模拟连接验证报文顺序。上面的 `--made90-ambient-check` 会实际改灯，需连接键盘后单独执行。

## 架构与模块清单

| 模块路径 | 职责与核心接口 |
| --- | --- |
| [`Package.swift`](Package.swift) | 为 `AgentDeckCore`、`AgentDeck` 和 `AgentDeckTests` 启用 Swift 6 严格并发检查。通过 SwiftPM 引入 [`swift-melgeek-made90`](https://github.com/TsichiChang/swift-melgeek-made90) 的 `Made90Lighting` 模块，最低版本为 `0.1.3` |
| [`Vendor/agent-monitor/`](Vendor/agent-monitor) | `src/serve.js` 统一处理 CLI 与内置进程的快照推送和关闭。`src/observe.js` 负责扫描、失败重试和停止扫描 |
| [`Sources/AgentDeck/AgentDeckMain.swift`](Sources/AgentDeck/AgentDeckMain.swift) | 极薄 `@main` 可执行入口，确保 `swift test` 不触发 `NSApplication.shared.run()` |
| [`Sources/AgentDeckCore/AppRuntime.swift`](Sources/AgentDeckCore/AppRuntime.swift) | CLI 参数分发、macOS 主菜单、多窗口与浮窗协同、热键回调及退出期 400ms 同步释放 |
| [`Sources/AgentDeckCore/AppUpdater.swift`](Sources/AgentDeckCore/AppUpdater.swift) | 基于 GitHub Releases 的版本比较、ETag 检查、流式下载、SHA-256 与代码签名校验及原子替换重启 |
| [`Sources/AgentDeckCore/SubprocessRunner.swift`](Sources/AgentDeckCore/SubprocessRunner.swift) | 统一有界子进程执行器（无管道死锁、结构化取消 `SIGTERM→SIGKILL`）、`T3Paths` 路径发现与只读 WAL SQLite 快照缓存 |
| [`Sources/AgentDeckCore/AgentMonitorRuntime.swift`](Sources/AgentDeckCore/AgentMonitorRuntime.swift) | 选择 Node，检查并同步运行文件。每次订阅分别管理进程启动、停止和异常重启 |
| [`Sources/AgentDeckCore/MonitorDaemon.swift`](Sources/AgentDeckCore/MonitorDaemon.swift) | 读取单个子进程的输出，按行解码快照，读完剩余输出再报告断开 |
| [`Sources/AgentDeckCore/DeckHarness.swift`](Sources/AgentDeckCore/DeckHarness.swift) | 校验工具标识，按 [`harnesses.json`](Vendor/agent-monitor/src/harnesses.json) 补充名称、宿主识别规则和插件启动命令 |
| [`Sources/AgentDeckCore/AgentMonitorSetup.swift`](Sources/AgentDeckCore/AgentMonitorSetup.swift) | 检测接入状态，预览配置变更，备份、写入或卸载受管配置 |
| [`Sources/AgentDeckCore/MonitorModels.swift`](Sources/AgentDeckCore/MonitorModels.swift) | `agent-monitor` NDJSON 协议模型、规范六态聚合结构 `MonitorSessionAggregate` 与活跃会话投影器 |
| [`Sources/AgentDeckCore/Models.swift`](Sources/AgentDeckCore/Models.swift) | 跨端领域模型 `DeckSession`、确认水位线、跨时区 RFC 3339 时间戳比较与 `ActionIntent` |
| [`Sources/AgentDeckCore/HostModels.swift`](Sources/AgentDeckCore/HostModels.swift) | `DeckHostKind`、`DeckHost` 路由载荷、`T3ThreadIdentity` 与本机 T3 可用性探测 `LocalT3AvailabilityDetector` |
| [`Sources/AgentDeckCore/T3HostAdapter.swift`](Sources/AgentDeckCore/T3HostAdapter.swift) | 只读 T3 `statev2.sqlite` 活跃线程关联目录（支持子代理血缘回溯，自动忽略已归档/已删除线程） |
| [`Sources/AgentDeckCore/HostResolver.swift`](Sources/AgentDeckCore/HostResolver.swift) | 进程祖先链环境检查、Codex `originator` 识别、无进程会话工作区宿主回退探测与密钥脱敏缓存 |
| [`Sources/AgentDeckCore/HostRouter.swift`](Sources/AgentDeckCore/HostRouter.swift) | 零 AppleScript 的跨宿主公开 CLI / URL Scheme 静默跳转器与空工作区免确认打开路由 |
| [`Sources/AgentDeckCore/T3Client.swift`](Sources/AgentDeckCore/T3Client.swift) | 可选 T3 **Host Action** 执行器 `T3HostActionService`（`t3 thread send` / `t3 thread start`）与只读项目目录发现 |
| [`Sources/AgentDeckCore/T3DesktopBridge.swift`](Sources/AgentDeckCore/T3DesktopBridge.swift) | T3 Code 桌面端激活与非连续 ANSI 键码 `⌘1…⌘9` 侧边栏快切事件合成 |
| [`Sources/AgentDeckCore/CommandGate.swift`](Sources/AgentDeckCore/CommandGate.swift) | 单次确认令牌状态机，锁定目标 **Session** / 工作区与指令正文，杜绝焦点漂移误发 |
| [`Sources/AgentDeckCore/SessionBoard.swift`](Sources/AgentDeckCore/SessionBoard.swift) | 按会话状态更新计数和全局 Attention Queue，单独维护侧栏筛选、收藏和选择 |
| [`Sources/AgentDeckCore/SessionReadState.swift`](Sources/AgentDeckCore/SessionReadState.swift) | 单独保存和恢复各会话的已读记录 |
| [`Sources/AgentDeckCore/SessionTransitions.swift`](Sources/AgentDeckCore/SessionTransitions.swift) | 跨快照规范六态边沿检测器（过滤初始基线、`stale` 抖动与正常退出，驱动隐私安全系统通知） |
| [`Sources/AgentDeckCore/DisplaySurface.swift`](Sources/AgentDeckCore/DisplaySurface.swift) | `DisplaySurface` 协议、统一广播快照 `DeckSurfaceSnapshot`、全局最高优灯箱蒸馏与 `DashboardSurfaceModel` |
| [`Sources/AgentDeckCore/DeckStore.swift`](Sources/AgentDeckCore/DeckStore.swift) | 接收会话快照，处理已读、Attention Queue 与 Anchor 跳转，向所有 `DisplaySurface` 广播变化 |
| [`Sources/AgentDeckCore/Preferences.swift`](Sources/AgentDeckCore/Preferences.swift) | `DeckPreferences`、`PreferenceEdit`、旧版配置向后兼容迁移、场景配置档与原子持久化 |
| [`Sources/AgentDeckCore/HotkeyModels.swift`](Sources/AgentDeckCore/HotkeyModels.swift) | `HotkeyShortcut`（修饰键与 `F13–F24` 单键录制判定）、`Made90KeyIndicatorMode` 三态灯位策略、`DeckAnchor` 与 `DeckHotkeyBindings` |
| [`Sources/AgentDeckCore/HotkeyCenter.swift`](Sources/AgentDeckCore/HotkeyCenter.swift) | 三层热键冲突校验、Carbon `RegisterEventHotKey` 生命周期、录制期热键挂起与静默动作分发 |
| [`Sources/AgentDeckCore/QuickSwitcher.swift`](Sources/AgentDeckCore/QuickSwitcher.swift) | 非抢焦 Spotlight 风格速切浮窗（`QuickSwitcherModel` / `QuickSwitcherPanelController`）与独立指令确认面板 |
| [`Sources/AgentDeckCore/DeckPermissions.swift`](Sources/AgentDeckCore/DeckPermissions.swift) | 事件驱动按需系统权限中心（仅「辅助功能」与「系统通知」两项）、签名检查与 `tccutil` 排障工具 |
| [`Sources/AgentDeckCore/LightingConfig.swift`](Sources/AgentDeckCore/LightingConfig.swift) | 201-LED 光幕预设（默认 / 专注 / 极简）、五态规则、缓动曲线、97 键静默底色与实时预览状态 `AmbientLiveState` |
| [`Sources/AgentDeckCore/AmbientActivity.swift`](Sources/AgentDeckCore/AmbientActivity.swift) | 汇总当前状态及对应的会话轮次，让界面预览与硬件共用优先级和提醒规则 |
| [`Sources/AgentDeckCore/Made90SurfaceLighting.swift`](Sources/AgentDeckCore/Made90SurfaceLighting.swift) | 在快照变化时准备键盘底色和按键颜色，逐帧组合灯箱与按键输出 |
| [`Sources/AgentDeckCore/Made90AmbientAnimator.swift`](Sources/AgentDeckCore/Made90AmbientAnimator.swift) | 纯确定性 201-LED 空间波形计算与跨状态平滑过渡引擎（几何委托 `Made90Geometry`） |
| [`Sources/AgentDeckCore/Made90LightingAdapter.swift`](Sources/AgentDeckCore/Made90LightingAdapter.swift) | MADE90 `0xFF60` 硬件 `DisplaySurface` 适配器（201-LED 灯箱 + 可选 97 键状态灯）、`--made90-ambient-check` 与 `AgentDeckCLI` |
| [`Sources/AgentDeckCore/DeckTheme.swift`](Sources/AgentDeckCore/DeckTheme.swift) | 自适应色彩系统、光学高光边框、GPU 脉冲光晕、`DeckSessionSignal` 与通用 Studio 控件库 |
| [`Sources/AgentDeckCore/DeckView.swift`](Sources/AgentDeckCore/DeckView.swift) | 主窗口自适应标签导航（控制台 / 可选预设动作 / 灯光）、实时遥测计数、状态栏重连与 `ConfirmationSheet` |
| [`Sources/AgentDeckCore/DashboardView.swift`](Sources/AgentDeckCore/DashboardView.swift) | 无上限并发活跃会话舞台、多维 Harness/Host/工作区筛选、快捷预设动作面板与右侧会话检视器 |
| [`Sources/AgentDeckCore/LightingView.swift`](Sources/AgentDeckCore/LightingView.swift) | 201-LED 实时光学预览台、状态优先级拖拽排序、过渡微调与共享 `Made90KeyMatrixSectionCard` |
| [`Sources/AgentDeckCore/MenuBarController.swift`](Sources/AgentDeckCore/MenuBarController.swift) | 动态菜单栏图标表面（`StatusBarIconSurface`）、非抢焦浮窗定位、键盘监听与右键快捷菜单 |
| [`Sources/AgentDeckCore/MenuBarPopoverView.swift`](Sources/AgentDeckCore/MenuBarPopoverView.swift) | 菜单栏双层会话视图（`PopoverInteractionModel`：顶部待处理队列 + 并发会话列表）与内联指令抽屉 |
| [`Sources/AgentDeckCore/SettingsWindowController.swift`](Sources/AgentDeckCore/SettingsWindowController.swift) | 独立 macOS 设置窗口控制器、全文搜索索引 `SettingsSearchIndex` 与 `SMAppService` 开机自启管理 |
| [`Sources/AgentDeckCore/SettingsView.swift`](Sources/AgentDeckCore/SettingsView.swift) | 预设动作编辑器（`CommandsView`）与七分区原生设置界面（含工具接入向导和只读插件、Anchor 工作台与自由热键录制器） |

## 许可证

本项目采用 MIT License 开源，详见 [LICENSE](LICENSE)。
