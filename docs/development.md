# Development, Debugging, and Release Guide

开发者与工程 Agent 的本地构建、测试、命令行诊断、依赖联调及发布说明。

## 模块分层架构（SwiftPM 4 Target）

`Package.swift` 将源码按严格单向依赖拆分为 4 个 Swift 6 Target（禁止添加 SPM `.process`/`.copy` 资源以兼容 `build.sh` `.app` 组装）：

- **`AgentDeckDomain`**（[`Sources/AgentDeckDomain/`](../Sources/AgentDeckDomain/)）：纯 `Foundation`（+ `CryptoKit`）领域层，零 `AppKit` / `SwiftUI` / `Made90Lighting` / `Carbon` / `SQLite3` 依赖。涵盖 `DomainPrimitives`、`DeckKeyCode`、`Models`、`MonitorModels`、`DeckHarness`、`HostModels`、`AttentionQueueNavigator`、`SessionStateEngine`、`CommandGate`、`Preferences`、`LightingConfig`、`AmbientActivity`、`HotkeyModels`、`DisplaySurface`。
- **`AgentDeckRuntime`**（[`Sources/AgentDeckRuntime/`](../Sources/AgentDeckRuntime/)）：依赖 `AgentDeckDomain` + `Made90Lighting`，零 `SwiftUI` / `AgentDeckUI` 依赖。负责内置 `agent-monitor` 守护与安装、宿主识别与路由（T3 / Codex Desktop / 终端 / 编辑器）、MADE90 `0xFF60` 灯效适配器与桥接、全局热键注册、权限与通知、自动更新、`StoreSlices`、`DashboardSurfaceModel` 及 `DeckStore`。
- **`AgentDeckUI`**（[`Sources/AgentDeckUI/`](../Sources/AgentDeckUI/)）：依赖 `AgentDeckDomain` + `AgentDeckRuntime`（零 `Made90Lighting` 直接依赖）。包含 SwiftUI/AppKit 控制台、菜单栏浮窗与顶部灯带、Quick Switcher、命令确认浮窗、灯光工作室及设置面板。
- **`AgentDeck`**（[`Sources/AgentDeck/`](../Sources/AgentDeck/)）：可执行入口与装配层（`AgentDeckMain.swift`、`AppRuntime.swift`），组合 `AgentDeckDomain`、`AgentDeckRuntime` 与 `AgentDeckUI`。

## 本地构建与运行

要求 macOS 14+、Swift 6 工具链（Xcode 或 Command Line Tools）以及本机 Node.js `>= 22.5`（`build.sh` 会校验仅链接 `/System/Library/` 与 `/usr/lib/` 的独立 `node` 二进制并内嵌签名至 `dist/AgentDeck.app/Contents/Resources/agent-monitor/runtime/bin/node`）。

```sh
# 构建并自动使用本机 Apple Development / Developer ID 证书签名
./build.sh
open dist/AgentDeck.app

# 覆盖构建版本与 build 号
./build.sh --version 0.2.1 --build 62

# 指定初始项目目录启动 GUI
open -a "$PWD/dist/AgentDeck.app" --args --project /path/to/workspace
```

## 验证与命令行诊断

```sh
# 运行全量 Swift XCTest 与 agent-monitor Node 集成测试
./test.sh

# 单独运行内置监控守护进程、CLI 扫描、慢速读取与父进程退出测试
node --test Tests/AgentMonitorTests/*.test.mjs

# 用 160 个会话、64 个项目和 12 个 Anchor 回放 30 次更新，输出主线程耗时中位数
swift test -c release --filter ProjectionPerformanceTests

# 只读列出当前 macOS 可见的 HID 接口元数据（0 设备打开）
./dist/AgentDeck.app/Contents/MacOS/AgentDeck --list-hid

# 只读检查 MADE90 0xFF60 Raw HID 候选接口与匹配结果（0 设备打开）
./dist/AgentDeck.app/Contents/MacOS/AgentDeck --made90-doctor

# 独立验证顶部 201 颗氛围光幕四态动效、固件 CRC ACK 与退出释放（需连接实体键盘）
./dist/AgentDeck.app/Contents/MacOS/AgentDeck --made90-ambient-check --seconds 4
```

## 同步内置 `agent-monitor`

[`agent-monitor`](https://github.com/TsichiChang/agent-monitor) 是独立仓库。AgentDeck 直接跟踪 [`Vendor/agent-monitor/`](../Vendor/agent-monitor/) 下的源码副本，构建时随应用打包；两个仓库的提交与推送互相独立。

- 内置监控基于上游 [`c1e012b`](https://github.com/TsichiChang/agent-monitor/commit/c1e012bc21a38e277ce3d26734f6ec58e04db5ab)（`src/`、`bin/`、`schemas/` 与上游零差异）。
- 修改通用监控逻辑时，先在独立仓库运行 `npm test` 与 `npm run conformance`，镜像同步到 `Vendor/agent-monitor/` 后仅保留 AgentDeck 专属的 `agentdeck-*.mjs` 宿主入口，再在 AgentDeck 运行 `./test.sh`。

### 核对 T3 / Codex / Antigravity 状态

- AgentDeck 通过原生会话编号关联 T3 线程，工作状态以内置监控为准；子代理状态汇总到所属主会话或分支会话。
- Codex 可能先取得写锁再将线程写入索引；部分线程尚未落盘索引时，监控会先显示已读到的会话并继续重试。
- T3 使用独立的 Antigravity 配置目录。[`Vendor/agent-monitor/agentdeck-t3-agy.mjs`](../Vendor/agent-monitor/agentdeck-t3-agy.mjs) 检查同一 Antigravity 进程是否同时打开索引与会话数据库，再读取原生状态；普通 `agy` 客户端仍按各自活跃列表扫描。
- 详见 [`docs/agent-runtime-integration.md`](agent-runtime-integration.md) 与 [`docs/dsh-integration-research.md`](dsh-integration-research.md)。

## 联调本地 `Made90Lighting`

默认构建使用 `Package.resolved` 锁定的远端版本。当 [`swift-melgeek-made90`](https://github.com/TsichiChang/swift-melgeek-made90) 位于同级目录时，可用 SwiftPM 编辑模式临时联调：

```sh
swift test --package-path ../swift-melgeek-made90
swift package resolve
swift package edit swift-melgeek-made90 --path "$(cd ../swift-melgeek-made90 && pwd)"
./test.sh
./build.sh
swift package unedit swift-melgeek-made90
```

编辑模式会在 `Packages/` 下创建指向本地仓库的链接，并可能暂时改动锁文件；结束联调后务必运行 `unedit` 并用 `git diff -- Package.resolved` 复核。

MADE90 硬件协议与研究文档见：
- [`docs/made90-raw-lighting.md`](made90-raw-lighting.md)
- [`docs/made90-hardware-setup.md`](made90-hardware-setup.md)
- [`docs/made90-codex-offline-validation.md`](made90-codex-offline-validation.md)

## 发布新版与自动更新链路

发布遵循**先同步并推送 `main`，再打 tag 并发布 GitHub Release** 的顺序，保证 `main` 始终最新：

```sh
# 本地一键发布（检查 main 同步 -> ./test.sh -> 更新 Info.plist -> 本机证书签名构建打包 -> push main -> 打 tag 推送 -> 发布 GitHub Release -> 安装本机）
./scripts/release.sh v0.2.1 --install

# 仅本地试构建、签名校验、打包 .zip 与 SHA256SUMS.txt（不提交、不推送、不发布）
./scripts/release.sh v0.2.1 --dry-run
```

也可在 GitHub Actions 手动触发 [`.github/workflows/release.yml`](../.github/workflows/release.yml)（`workflow_dispatch`，仅允许从 `main` 触发，构建校验通过后自动更新 `Info.plist` 并 push 回 `main`，再创建 Release）。

应用内自动更新由 [`Sources/AgentDeckRuntime/AppUpdater.swift`](../Sources/AgentDeckRuntime/AppUpdater.swift) 负责，覆盖 ETag 条件检查、GitHub 官方域名白名单、流式 SHA-256 校验、`ditto` 解压 + `CFBundleIdentifier` / 版本号 / `codesign --verify --deep --strict` 验证及退出后原子替换回滚。
