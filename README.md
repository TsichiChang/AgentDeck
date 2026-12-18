# AgentDeck

A native macOS control deck for T3 Code. No physical keyboard, vendor driver, HID entitlement, external API key, or cloud service required.

## 功能

- 通过本机 `t3` CLI 轮询多个已注册项目的真实会话；显示模型、状态、待处理请求数量和更新时间。
- 每页六个虚拟 Agent 槽位；轮询状态时保持顺序，多页展示更多会话，支持项目过滤、收藏及手动优先排序。
- 七个可编辑命令键和自定义指令；发送与新建会话都需要明确确认目标和内容。
- 可选全局快捷键（统一前缀 `Ctrl+Option+Command`）：`1…6` 选择槽位，`Q/W/E/R/T/Y/U` 准备命令 1…7，`[` / `]` 翻页，`0` 刷新，`D` 打开控制台。支持组合键映射的实体键盘可以使用这些快捷键；不区分设备来源。应用内 `Command+1…6` 选择槽位。
- 菜单栏实时浮窗（Control Center 风格非抢焦面板）：动态状态光点/计数图标、顶部 201 颗光幕预览、需处理会话置顶、键盘导航（`↑↓`/`↩`/`⌘K`/`1–6`/`Esc`）、内联快捷指令抽屉、浮窗钉住及右键菜单。
- 独立原生 macOS 设置窗口（`⌘,`）：半透明侧边栏分组导航、实时全文检索（`⌘F`）、外观与菜单栏样式实时预览、开机自启（`SMAppService`）、槽位工程绑定、硬件与按需权限中心。
- 虚拟 RGB、氛围灯跟随、配置档保存与切换。
- MADE90 软件模拟器：在应用内模拟接入/拔出、六个 Agent 键、七个逻辑命令键、翻页及灯光帧；无需实体设备，不注册虚拟 HID。
- 本地配置持久化，断开连接时保留上次数据并标记过期，禁用对过期会话的指令发送。

## 本地构建与运行

要求 macOS 14+、Apple Command Line Tools（`xcode-select --install`）、已安装且运行的 T3 Code CLI。没有第三方依赖；构建脚本直接使用 `swiftc`，不要求完整 Xcode。

```sh
./build.sh
open dist/AgentDeck.app
```

第一次使用，进入「设置」，添加已在 T3 中注册的项目目录。若从 T3 项目内的开发目录运行，也可以指定默认项目：

```sh
open -a "$PWD/dist/AgentDeck.app" --args --project /path/to/project
```

也可设置 `AGENTDECK_T3` 来指定 CLI 路径。默认尝试 `~/.local/bin/t3` 等常见安装位置。

### 实体 MADE90（有线 USB 已真机验收）

1. 用 USB 数据线直接连接电脑，确认键盘处于 **Codex 模式**（默认数字区 Agent 1–6 映射；实测蓝牙 BLE 仅暴露标准 HID，2.4G 尚未实机验收）。
2. 启动 AgentDeck，添加已注册的 T3 项目，在「设置 → 实体 MADE90」开启「启用 MADE90 原生键盘接入（0xFF00）」与可选的「启用顶部 201 颗氛围灯控制（0xFF60）」。如系统要求，在「隐私与安全性 → 输入监控」授权 AgentDeck 并重启应用。
3. 等待连接状态显示 `0.4.1-made90`，按数字区 A1–A6 即可切换槽位并实时同步六键状态灯；顶部 201 颗光幕支持跟随「当前选中」槽位或固定 `A1–A6`，关闭开关、将跟随设为关闭或退出应用时自动恢复原厂灯效。功能键可另行启用，只准备命令草稿。
4. 如需避免灯色被覆写，先退出占用 `0xFF00` 的 ChatGPT/Codex App 或 HIVE。使用 `--made90-doctor` 只读检查 Codex 与氛围灯候选接口。

`--made90-check` 使用生产 HID 驱动验证版本握手与 A1–A6 按键（`--lights` 另测六色状态灯）；`--made90-ambient-check` 独立验证顶部 201 颗光幕接管、固件 ACK 与自动释放。可控对象目前是 T3 托管会话，包括 T3 中的 Claude Code 和 Pi；不附着独立终端会话。详见 [实体接入及真机验收](docs/made90-hardware-setup.md)。

### 无键盘模拟联调

进入「模拟器」标签，点击「模拟接入」。A1–A6 对应当前页六个真实 T3 会话槽位；C1–C7 仅准备命令草稿，仍需人工确认。灯光显示模拟设备最近接收到的 `DeckFrame`，包括六槽 RGB、氛围灯和已接收帧数。重复状态帧不计数；模拟拔出后按键与灯光更新停止，重新接入立即同步当前状态。该模式只模拟软件的逻辑输入输出，不冒充实体 MADE90，不证明 HIVE 私有报文或真机 RGB 兼容性。

同一逻辑信号样本可在自动测试和真实 T3 只读联调中重复播放：

```sh
./dist/AgentDeck.app/Contents/MacOS/AgentDeck --replay-signals Tests/Fixtures/made90-logical-v1.json --project /path/to/project
```

输出每个事件的已接受逻辑输入、选中槽位、是否有待确认草稿、灯光帧及接入状态。`agentdeck.logical.v1` 是本项目的模拟格式，不是 HIVE 报文；`hiveVerified: false` 明确表示原生 MADE90 设备/协议尚未验证。回放不修改用户配置、不打开项目、不发送或新建 T3 会话；任何外来格式、未知逻辑键或确认事件都会在回放前被拒绝。

另有实际 HIVE 网页通用键盘测试中观察的普通上排 1–6 事件样本：

```sh
./dist/AgentDeck.app/Contents/MacOS/AgentDeck --replay-signals Tests/Fixtures/hive-keyboard-tester-top-row-v1.json --project /path/to/project
```

此文件是 UI 观察值的转录，不是 HIVE 导出格式或厂商原生报文。详细验收、数字区测试的限制及来源见 [HIVE 信号补充调查](docs/made90-signal-research.md)。

### Codex 专有协议报告级离线回放

依据官方 MADE90 V1.0.6 固件中的 HID 描述符、JSON 消息模板及原版 Micro 实测分包协议，离线模拟完整输入与六槽状态输出：

```sh
./dist/AgentDeck.app/Contents/MacOS/AgentDeck --replay-codex-reports Tests/Fixtures/made90-codex-wire-synthetic-v1.json --project /path/to/project
```

30 步场景覆盖两种参考传输布局、六键、分包、报告错误、重复按下、断开/重连与刷新。输出是 mock 显示器解码出的六路状态色及报告数量；`synthetic: true`、`hardwareVerified: false`、`hiveVerified: false`、`readOnly: true` 明确表示非真机、非厂商验收且不发送 T3 指令。自动测试同时覆盖混合 Claude Code/Pi 会话和连接失败后的 unknown 状态灯。参见 [报告级适配与离线测试](docs/made90-codex-offline-validation.md)。

## 验证

```sh
./test.sh
# 只读探测真实 T3，不发送任何消息
./dist/AgentDeck.app/Contents/MacOS/AgentDeck --probe /path/to/project
# 只读列出 macOS 当前可见的 HID 接口元数据（不读取按键，不写入报告）
./dist/AgentDeck.app/Contents/MacOS/AgentDeck --list-hid
# 只读检查 MADE90 Codex 与顶部氛围灯候选接口
./dist/AgentDeck.app/Contents/MacOS/AgentDeck --made90-doctor
# 独立验证版本及六键（默认不写灯）
./dist/AgentDeck.app/Contents/MacOS/AgentDeck --made90-check
# 可选六色灯测试，必须实际观察灯色
./dist/AgentDeck.app/Contents/MacOS/AgentDeck --made90-check --seconds 60 --lights
# 独立验证顶部 201 颗光幕氛围灯（结束后自动恢复原灯效）
./dist/AgentDeck.app/Contents/MacOS/AgentDeck --made90-ambient-check --seconds 4
```

测试覆盖槽位稳定性、同步预算、通知状态转换、配置迁移与保护、命令确认和 CLI 取消；所有发送行为测试使用本地模拟客户端或临时无副作用的模拟 CLI。实际只读探测使用 CLI `thread list` 和 `thread show --messages 0`。

## 架构

| 模块 | 职责与接口 |
| --- | --- |
| `Sources/Models.swift` | 会话、状态、设备无关输入 `DeckInput` 与灯光帧 `DeckFrame` |
| `Sources/SessionBoard.swift` | 六槽位、稳定排序、去重、分页、项目过滤和选择不变量 |
| `Sources/Made90Simulator.swift` | 软件设备连接生命周期、逻辑按键去重及灯光帧接收 |
| `Sources/DeckSignalTrace.swift` | 带明确格式标识的逻辑事件样本、回放结果及只读 T3 adapter |
| `Sources/Made90SimulatorView.swift` | 模拟设备操作与灯光显示界面 |
| `Sources/HIDInventory.swift` | 只读枚举系统已发现的 HID 接口 |
| `Sources/Made90HIDController.swift` | macOS Codex HID（`0xFF00`）接入、权限、设备连接与非独占输出 |
| `Sources/Made90AmbientController.swift` | macOS 顶部 201 颗光幕氛围灯（`0xFF60`）接管、保活、ACK 校验与退出释放 |
| `Sources/Made90LightingPreview.swift` | MelGeek `0x0F` Raw HID 灯控编解码（有线 `0x00` / 2.4G `0x01`）与 CRC16 ACK 解析 |
| `Sources/Made90HardwareSession.swift` | 设备身份过滤、只读版本握手及验证后的按键/灯光路由 |
| `Sources/SessionSynchronizer.swift` | 通过 `refresh` 获取并合并会话快照，控制并发、详情预算、缓存和错误 |
| `Sources/CommandGate.swift` | 单次确认令牌、不可变目标、草稿及发送生命周期 |
| `Sources/Preferences.swift` | `PreferenceEdit` 类型化修改、兼容读取、约束校验、配置档及原子持久化 |
| `Sources/SessionTransitions.swift` | 独立记录可靠状态变化，忽略过期和含糊的运行状态，避免重复通知 |
| `Sources/T3Client.swift` | `T3Serving` 接口的本地 CLI adapter；直接参数调用、取消及超时 |
| `Sources/DeckStore.swift` | 主线程状态发布、模块协调、轮询生命周期和用户操作路由 |
| `Sources/DeckView.swift` | 窗口布局、四标签导航、可交互遥测计数与状态栏深链、确认对话框 |
| `Sources/DashboardView.swift` | 会话控制台、槽位、详情与指令输入 |
| `Sources/MenuBarController.swift` | 动态菜单栏图标渲染、Control Center 浮窗定位与键盘事件、右键菜单 |
| `Sources/MenuBarPopoverView.swift` | 菜单栏实时浮窗界面、筛选器、钉住模式与内联快捷指令抽屉 |
| `Sources/SettingsWindowController.swift` | 独立设置窗口控制器、侧边栏导航与全文搜索索引、`SMAppService` 登录项 |
| `Sources/SettingsView.swift` | 命令键工作室与六分区侧边栏设置界面，通过类型化配置接口修改 |
| `Sources/App.swift` | macOS 主菜单栏、窗口协同、全局快捷键与系统通知 |

### 五轮架构优化

1. **领域状态**：`SessionBoard` 集中维护会话、槽位和选择，避免每个调用者重复维护一致性。
2. **同步调度**：`SessionSynchronizer` 集中处理列表与详情请求；同时最多 4 个 CLI 调用，每轮最多 12 个详情，优先可见槽位并轮换后台任务。
3. **命令生命周期**：`CommandGate` 确保确认只能执行一次，目标不随界面选择改变；CLI 取消会请求终止所属进程，不自动重试写请求。
4. **配置**：通过 `PreferenceEdit` 校验并持久化后才发布修改；兼容缺少字段的旧配置，对不可读文件拒绝覆盖。若配置损坏，请先备份或修复原文件再修改设置。
5. **状态观察与界面**：通知基线独立于显示状态，详情读取失败不会产生重复等待通知；拆分控制台与设置界面，根视图保留切换标签时的草稿状态；启动时只查询既有通知权限。

模块设计以小接口、高 depth 和 locality 为目标。`T3Serving` 是生产 CLI adapter 与测试 adapter 共用的 seam；实验性实体接入使用 `DeckInput` / `DeckFrame`，不影响会话管理。本项目不包含 HIVE 专有应用或资源，也不模拟真实 HID 设备身份。

## 第一版边界

- T3 CLI 已验证支持 `thread list/show/start/send`；没有直接列举项目、批准权限请求、拒绝权限请求、中断任务或重配运行中模型的公开命令。因此项目通过用户选择目录配置，权限确认、中断和模型调整留在 T3 原始会话中。待处理请求计数通过 `thread show --messages 0` 获取，每轮最多查询 12 个活跃/可见会话；未查询的请求数量显示未知。
- 线程打开使用 T3 返回的官方会话链接；其他情况回落到 `t3 app <project>`。链接实际打开位置取决于 T3 的客户端设置。
- 应用只在用户明确确认后发送指令，不自动审批、不中断正在运行的会话。CLI 的发送会按 T3 规则排队，超时不自动重试。
- 实体 MADE90 有线 USB（`0xFF00` Codex 按键/六键状态灯 + `0xFF60` 顶部 201 颗氛围灯）均已完成真机验收并可按需在设置中开启；默认仍为关闭。没有系统级虚拟 HID；蓝牙实测仅暴露标准 HID，2.4G 与休眠重连待单独验证。详见 [实体接入](docs/made90-hardware-setup.md)、[官方固件 Codex 接口调查](docs/made90-firmware-codex.md)、[MADE90 Raw HID 灯光路径](docs/made90-raw-lighting.md) 和 [T3 / Claude Code / Pi 接入](docs/agent-runtime-integration.md)。
- 本地构建使用 ad-hoc 签名，不是公证分发包。全局快捷键与通知默认关闭，用户可在设置中开启。配置存储于 `~/Library/Application Support/AgentDeck/preferences.json`，不在仓库内。应用不保存会话正文。
