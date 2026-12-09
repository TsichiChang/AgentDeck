# AgentDeck

A native macOS control deck for T3 Code. No physical keyboard, vendor driver, HID entitlement, external API key, or cloud service required.

## 功能

- 通过本机 `t3` CLI 轮询多个已注册项目的真实会话；显示模型、状态、待处理请求数量和更新时间。
- 每页六个虚拟 Agent 槽位；轮询状态时保持顺序，多页展示更多会话，支持项目过滤、收藏及手动优先排序。
- 七个可编辑命令键和自定义指令；发送与新建会话都需要明确确认目标和内容。
- 可选全局快捷键（统一前缀 `Ctrl+Option+Command`）：`1…6` 选择槽位，`Q/W/E/R/T/Y/U` 准备命令 1…7，`[` / `]` 翻页，`0` 刷新，`D` 打开控制台。支持组合键映射的实体键盘可以使用这些快捷键；不区分设备来源。应用内 `Command+1…6` 选择槽位。
- 菜单栏入口、运行与待处理计数，可选系统通知。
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

### 实体 MADE90（实验性，尚无本项目真机验收）

1. 首次建议用 USB 数据线直接连接电脑，并用 HIVE 将 MADE90 切到 **Codex 模式**。使用键盘默认的数字区 Agent 1–6 映射。
2. 启动 AgentDeck，添加已注册的 T3 项目，在「设置 → 实体 MADE90」开启原生接入。如系统要求，在「隐私与安全性 → 输入监控」授权 AgentDeck，必要时重启应用。
3. 等待连接状态显示 `0.4.1-made90`，在有会话的槽位试按 A1–A6。状态信息只证明版本握手或系统接受输出，不等于已观察到实体灯色。功能键可另行启用，只准备命令草稿。
4. 超时或设备被占用时，先确认 HIVE 已经完成模式配置，再关闭可能占用 HID 的程序，拔插键盘或重新开关接入选项。使用 `--made90-doctor` 检查候选数；该命令不打开设备、不读按键、不写报告。

已备好驱动、构建产物和到货当天的独立验收工具，无需从零开发。`--made90-check` 使用生产 HID 驱动检查版本和六键重复按下/释放，不连接 T3；显式指定 `--lights` 可另测六色状态灯。尚无真机验收，因此不保证实际硬件表现或不同连接方式兼容性。可控对象目前是 T3 托管会话，包括 T3 中的 Claude Code 和 Pi；不附着独立终端会话。详见 [实体接入及首次验收](docs/made90-hardware-setup.md)。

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
# 只读检查 MADE90 Codex 候选接口与拒绝原因
./dist/AgentDeck.app/Contents/MacOS/AgentDeck --made90-doctor
# 到货后，关闭 GUI/HIVE/Codex App，独立验证版本及六键（默认不写灯）
./dist/AgentDeck.app/Contents/MacOS/AgentDeck --made90-check
# 可选六色灯测试，必须实际观察灯色
./dist/AgentDeck.app/Contents/MacOS/AgentDeck --made90-check --seconds 60 --lights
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
| `Sources/Made90HIDController.swift` | 实验性 macOS HID 接入、权限、设备连接与非独占输出 |
| `Sources/Made90HardwareSession.swift` | 设备身份过滤、只读版本握手及验证后的按键/灯光路由 |
| `Sources/SessionSynchronizer.swift` | 通过 `refresh` 获取并合并会话快照，控制并发、详情预算、缓存和错误 |
| `Sources/CommandGate.swift` | 单次确认令牌、不可变目标、草稿及发送生命周期 |
| `Sources/Preferences.swift` | `PreferenceEdit` 类型化修改、兼容读取、约束校验、配置档及原子持久化 |
| `Sources/SessionTransitions.swift` | 独立记录可靠状态变化，忽略过期和含糊的运行状态，避免重复通知 |
| `Sources/T3Client.swift` | `T3Serving` 接口的本地 CLI adapter；直接参数调用、取消及超时 |
| `Sources/DeckStore.swift` | 主线程状态发布、模块协调、轮询生命周期和用户操作路由 |
| `Sources/DeckView.swift` | 窗口布局、标签导航、持续存在的界面草稿状态、确认对话框 |
| `Sources/DashboardView.swift` | 会话控制台、槽位、详情与指令输入 |
| `Sources/SettingsView.swift` | 命令编辑和设置界面，通过类型化配置接口修改 |
| `Sources/App.swift` | macOS 窗口、菜单栏、系统快捷键和通知权限 |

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
- 实体 MADE90 Codex HID 传输已实现为实验选项，默认不打开设备；握手、按键和六键状态色通过离线模拟，实体效果及和 HIVE/Codex 共存仍待实机验收。没有系统级虚拟 HID；独立 Raw HID 氛围灯目前仅离线编码，不向实体设备发送。详见 [实体接入](docs/made90-hardware-setup.md)、[官方固件 Codex 接口调查](docs/made90-firmware-codex.md)、[MADE90 Raw HID 灯光路径](docs/made90-raw-lighting.md) 和 [T3 / Claude Code / Pi 接入](docs/agent-runtime-integration.md)。
- 本地构建使用 ad-hoc 签名，不是公证分发包。全局快捷键与通知默认关闭，用户可在设置中开启。配置存储于 `~/Library/Application Support/AgentDeck/preferences.json`，不在仓库内。应用不保存会话正文。
