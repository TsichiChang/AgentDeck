# AgentDeck

A native macOS control deck for AI coding agents and T3 Code. No vendor driver, HID entitlement, Input Monitoring permission, external API key, or cloud service required.

## 功能

- 通过本机 `t3` CLI 与本地状态库观测多个已注册项目的真实会话；显示模型、状态、待处理请求数量和更新时间。
- 会话槽位、项目过滤、收藏与优先级排序，结合七个可编辑命令键与确认门控（发送与新建会话均需明确确认目标和内容）。
- 可选全局快捷键（统一前缀 `Ctrl+Option+Command`）：`1…6` 选择槽位，`Q/W/E/R/T/Y/U` 准备命令 1…7，`[` / `]` 翻页，`0` 刷新，`D` 打开控制台。
- 菜单栏实时浮窗（Control Center 风格非抢焦面板）：动态状态光点/计数图标、顶部 201 颗光幕预览、需处理会话置顶、键盘导航（`↑↓`/`↩`/`⌘K`/`1–6`/`Esc`）、内联快捷指令抽屉、浮窗钉住及右键菜单。
- 独立原生 macOS 设置窗口（`⌘,`）：半透明侧边栏分组导航、实时全文检索（`⌘F`）、外观与菜单栏样式实时预览、开机自启（`SMAppService`）、槽位工程绑定、MADE90 硬件光幕与按需权限中心。
- MADE90 顶部 201 颗氛围光幕（基于独立开源 Swift Package [`Made90Lighting`](https://github.com/TsichiChang/Made90Lighting)，走 `0xFF60` MelGeek Raw HID 协议）：日常保持键盘**普通模式**即可使用，无需开启 Codex 模式、无需「输入监控」权限，与同时打开的 ChatGPT / Codex 桌面客户端零冲突并存；关闭或退出时同步发送 `0x85(0)` 恢复键盘原厂灯效。

## 本地构建与运行

要求 macOS 14+、Swift 6 工具链（Xcode 或 Command Line Tools）。工程使用 SwiftPM（`Package.swift`）管理 `AgentDeckCore`、`AgentDeck`、`AgentDeckTests` 及 `Made90Lighting` 依赖，`build.sh` 自动完成 Release 构建、组装 `dist/AgentDeck.app` 并优先使用本机 `Apple Development` / `Developer ID Application` 证书签名以维持系统隐私权限持久化。

```sh
./build.sh
open dist/AgentDeck.app
```

也可指定默认项目目录启动：

```sh
open -a "$PWD/dist/AgentDeck.app" --args --project /path/to/project
```

### 实体 MADE90 顶部 201 颗氛围光幕（`0xFF60` Raw HID）

1. 通过有线 USB 或 2.4G 无线接收器连接 MelGeek MADE90（保持键盘**普通模式**即可，无需切换 Codex 模式；蓝牙 BLE 仅暴露标准 HID，不支持 Raw HID 灯控）。
2. 在「设置 → 实体硬件」开启「启用氛围光幕控制」，或在「灯光」标签页调整预设（标准 / 专注 / 极简）、优先级顺序、波形和过渡曲线。
3. 关闭开关、空闲设为「交还原生灯效」或退出 AgentDeck 时，自动发送 `0x85(0)` 交还键盘板载灯效。

## 验证

```sh
swift test
./test.sh
# 只读探测真实 T3，不发送任何消息
./dist/AgentDeck.app/Contents/MacOS/AgentDeck --probe /path/to/project
# 只读列出 macOS 当前可见的 HID 接口元数据（0 设备打开）
./dist/AgentDeck.app/Contents/MacOS/AgentDeck --list-hid
# 只读检查 MADE90 0xFF60 Raw HID 候选接口（0 设备打开）
./dist/AgentDeck.app/Contents/MacOS/AgentDeck --made90-doctor
# 独立验证顶部 201 颗光幕四态动效、固件 ACK 与自动释放
./dist/AgentDeck.app/Contents/MacOS/AgentDeck --made90-ambient-check --seconds 4
```

## 架构

| 模块 | 职责与接口 |
| --- | --- |
| `Package.swift` | SwiftPM 包清单（Swift 6 严格并发，`AgentDeckCore` 库、`AgentDeck` 可执行目标、`AgentDeckTests` 测试目标及 `Made90Lighting` 依赖） |
| `Sources/AgentDeck/AgentDeckMain.swift` | 极薄 `@main` 可执行入口，确保 `swift test` 不触发 `NSApplication.shared.run()` |
| `Sources/AgentDeckCore/AppRuntime.swift` | CLI 参数分发、macOS 主菜单栏、窗口协同、全局快捷键与系统通知 |
| `Sources/AgentDeckCore/Made90LightingAdapter.swift` | `Made90LightingController` + `Made90AmbientEngine` 适配器、`--made90-ambient-check`、`--made90-doctor` 与 `--list-hid` |
| `Sources/AgentDeckCore/Made90AmbientAnimator.swift` | 顶部 201 颗光幕状态仲裁、平滑跨态过渡与波形渲染引擎（几何委托 `Made90Geometry`） |
| `Sources/AgentDeckCore/LightingConfig.swift` | 光幕预设、状态规则、过渡曲线与实时 UI 镜像状态 `AmbientLiveState` |
| `Sources/AgentDeckCore/Models.swift` | 会话、状态、输入 `DeckInput` 与操作意图 `ActionIntent` |
| `Sources/AgentDeckCore/SessionBoard.swift` | 会话集合、稳定排序、去重、项目过滤和选择状态 |
| `Sources/AgentDeckCore/SessionSynchronizer.swift` | 并发受控的会话快照刷新与详情合并 |
| `Sources/AgentDeckCore/CommandGate.swift` | 单次确认令牌、不可变目标、草稿及发送生命周期 |
| `Sources/AgentDeckCore/Preferences.swift` | `PreferenceEdit` 类型化修改、旧配置无损迁移、配置档与原子持久化 |
| `Sources/AgentDeckCore/DeckPermissions.swift` | 按需系统权限中心（辅助功能与系统通知，无需输入监控权限）与签名状态检测 |
| `Sources/AgentDeckCore/T3Client.swift` | `T3Serving` CLI 与本地只读 `statev2.sqlite` 缓存适配器 |
| `Sources/AgentDeckCore/T3DesktopBridge.swift` | T3 桌面端激活、快捷键触发与线程链接跳转 |
| `Sources/AgentDeckCore/DeckStore.swift` | `@MainActor` 状态协调、轮询生命周期与用户操作路由 |
| `Sources/AgentDeckCore/DeckView.swift` | 主窗口三标签（控制台 / 命令 / 灯光）导航、实时遥测计数与确认弹窗 |
| `Sources/AgentDeckCore/DashboardView.swift` | 会话控制台、详情与指令草稿区 |
| `Sources/AgentDeckCore/LightingView.swift` | 201-LED 光学预览台、预设与状态波形编辑器 |
| `Sources/AgentDeckCore/MenuBarController.swift` | 动态菜单栏图标渲染、Control Center 浮窗定位与右键菜单 |
| `Sources/AgentDeckCore/MenuBarPopoverView.swift` | 菜单栏实时浮窗界面、筛选器与快捷指令抽屉 |
| `Sources/AgentDeckCore/SettingsWindowController.swift` | 独立设置窗口控制器、全文检索索引与 `SMAppService` 登录项 |
| `Sources/AgentDeckCore/SettingsView.swift` | 命令工作室与六分区原生设置界面 |
