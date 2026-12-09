# MADE90 Codex 模式：原版 Codex Micro 主机端互操作路径

调查日期：2026-12-09。本文承接 [HIVE 配置层调查](made90-hive-implementation-research.md) 和 [普通按键测试调查](made90-signal-research.md)，不再分析 HIVE 内部实现，重点是原版 Work Louder Codex Micro 的主机侧集成能否为 MADE90 → AgentDeck → T3 / Claude Code / Pi 提供可验证的路径。本次仅通过 HTTPS 读取官方指南、官方 SDK/插件和独立项目的公开源码与作者自己的测试记录；未安装或运行第三方软件、未连接实物、未发送 HID 写入、未修改固件。引用的 GitHub 源码固定到本次查询的 commit；“实测”均指所引作者报告的原版硬件实测，不是 AgentDeck 自己的实物测试。

## 1. 结论与选型

**原版 Codex Micro 已有可信的主机侧第三方集成先例，而且存在正式、经过真机测试的 Work Louder SDK + Claude Code 插件。MADE90 是否支持这些路径仍未知。** 购买 MADE90 之前，不能将原版的成功直接当成 MADE90 兼容性保证。

| 路径 | 原版 Codex Micro 的证据 | MADE90 的证据与决策 |
|---|---|---|
| MelGeek HIVE + Codex App | 原版由 Codex App 支持（[OpenAI 产品页][oai]） | 官方明确支持此配置流程（[MelGeek 指南][guide]）；目的仅为 Codex，不提供 T3/Pi 适配接口 |
| Work Louder Input + InputKit + 自己的桥接器 | 官方 SDK 与 Claude 插件；后者 2026-12-03 真机测试记录（[SDK][sdk]、[测试记录][wtest]） | **首选候选**，前提是厂商确认兼容并由真实 Input 枚举、授权、识别 API Smart Actions 与写灯成功；未列 MADE90 |
| 直接主机 HID 控制，不运行 Input/Codex | FreeMicro 实测读键与写灯；thannous 项目在多个固件有写灯实测（[FreeMicro][free]、[HID 实测][thproto]） | **条件备选**，实际设备的输入、协议、许可与灯光语义均仍未知；不得以模拟原版身份代替验证 |
| 标准键 + AgentDeck 六槽逻辑 + 虚拟状态显示 | 不依赖 Micro 专有协议 | [现有普通按键调查](made90-signal-research.md) 已回放验证普通键事件；实体 MADE90 标准键映射仍需确认；不是原生 Codex 模式或实体灯集成 |
| 模拟 Micro 设备或替换 Codex App HID 组件 | 社区另有此类项目；[thannous 协议说明][thproto] 明确区分它们和直接 HID | 不采用；不能证明真实 MADE90 主机互操作，不模拟生产设备身份、不改动 Codex/HIVE 判断或绕过授权 |

特别是：官方已有 Claude Code 插件，说明 **Codex Micro 的六键与实体状态灯并非只能被 Codex 使用**（适用于其支持的原版硬件）；这并不意味着 MADE90 官方同意或支持 InputKit，也不意味着 T3/Pi 已经受支持。

## 2. 官方 MelGeek 指南究竟要求哪些客户端？

直接读取 [MelGeek Codex 模式使用指南][guide] 完整 HTML 的正文（不是搜索摘要）：

> 开始前：✓ 已安装 HIVE 桌面端和 Codex App；✓ MADE90 已连接，且 HIVE 能识别设备。

流程为（1）HIVE → MADE90 → 超控岛 → Codex 模式；（2）HIVE 中为数字区按键或旋钮分配 Codex Micro 键位，或沿用出厂映射；（3）Codex App → 设置 → Codex Micro，设置对应键位的操作。官方文字：“将 MADE90 数字区映射为 Codex Micro，使用实体按键操作 Codex。”

**全文没有提到安装或运行 Work Louder Input。** 因此不能把 Work Louder Input 写成 MADE90 原厂指南的必需项。也不能把“没有写”当作原厂保证不依赖任何其他组件、或 HIVE 配置后可退出全部客户端。Codex App 被明确列为安装要求。[OpenAI 原版 Micro 产品页][oai] 则在 Software 列项列出 ChatGPT Codex 与 Work Louder Input，并介绍原版实时状态 RGB；没有提到 MADE90，亦未说明两软件各自什么时候必须运行。两个产品的安装/配置要求不能互相替换。

指南证明的是物理键与 Codex **逻辑功能**的官方联动，未说明 USB/BLE 的报告契约、第三方发现机制、普通输入路由或 InputKit API 对该设备的兼容性。HIVE 的 Codex Micro 标签不足以证明相同的设备运行时接口。

## 3. Work Louder 正式 SDK：最佳第三方接口候选

### 3.1 文档与范围

官方 [worklouder/input-kit README][sdk]、[API 文档][api]、[类型契约][contracts]，主分支快照 `193eabc58b2f`（2026-12-01，v0.5.0 版本合并）说明：

- `@worklouder/input-kit` 是零运行时依赖的 JS/TS 客户端，Node.js ≥22.4 或具有标准 WebSocket 与 TextEncoder 的运行时；ESM/CJS 可用。**Work Louder Input 必须正在运行**，本机默认端点 `ws://127.0.0.1:19147/input`，仅 loopback。
- 首次 `requestAuthorization()` 由 Input 向用户请求授权；保管返回凭据并在相同 Origin 以 `authenticate()` 重新认证。浏览器与 Node 的授权不能直接互用。不复用官方插件的身份或 token。
- `getDevices()` 返回当前 Input 版本支持、已 ready 的设备；README 明确列 Creator Micro V2 和 Codex Micro，需连接、keymap ready。设备 ID 是运行时 ID，重连可能变化。`getDeviceInfo()` 返回传输方式、状态、层等快照；`devicesUpdated`、`deviceInfoChanged` 用于更新。
- `keyTriggered` 是映射为 **API Smart Action** 的事件（含 `deviceId`、`identifier`、`action` = `press`/`release`/`click`），不是全局普通键盘监听，也不必然产生原厂 A1–A6 事件。`setKeyLighting` 是按 API Smart Action identifier 设置灯光，不是任意物理键位置的通用 LED API。`addLayer` 需要目标布局及键码均受支持；`setActiveProfileLayer` 切换配置。新增层、切换层都是需要确认的持久化/设备操作，而非纯只读发现。
- SDK 会序列化、节流写入；公开限额为每连接 65 次/10 秒及每设备 USB 60 / BLE 40 次/10 秒，后者为多个客户端共享且包含层选择、灯光、新增层。无需逐帧刷新所有灯；仅变化时合并写入，重连时重绘。明确区分 API 成功响应与实际可见效果。[API 文档][api]

这条路线无需 AgentDeck 自己解码 HID，macOS Swift 前端可通过自己的受授权、版本固定的本地 SDK 桥接器接入，而不是复制厂商硬件身份。目前没证据说明 Input 接受 MADE90。底层硬件成功连接 Codex App，也不能推出 Input 会把它列为 ready device。

### 3.2 官方 Claude Code 插件：比概念 SDK 更强的证据

[worklouder/claude-plugin README][wplugin]、[设备接口源码][wdevice]、[架构][warch]、[硬件测试记录][wtest]，快照 `14a3ea9c73ec`（2026-12-03，发布 v1.3.0）：

- macOS；Input WebSocket API 可用、连接受支持设备后配对，用户再确认安装 `Claude-CLI` 或 `Claude-Desktop` 层。设备源码白名单仅含 `codex_micro`、`creator_micro_v2`、`creator_micro_v2_base`、`creator_micro_v2_pro`。没有 MADE90。
- 插件将最先观测到的六条 eligible 会话绑定六个 Agent Keys，通过 `keyTriggered`、`claude.agent.1`…`claude.agent.6` 选择会话、通过 `setKeyLighting` 表示 idle（白）、working（蓝）、awaiting input（琥珀）、completed（绿）、turn failed（红）、unassigned（熄灭），最近选择的会话脉动。源码中是实际 InputKit 调用，不是一个设备模拟器。
- 终端按精确 TTY 经 macOS Automation/AppleScript 定位 Terminal、iTerm2、Ghostty 的 tab/pane；支持 Claude Desktop Code 会话。其他终端（例如 VS Code、Warp）及 tmux/screen 仅显示灯、不自动定位；`claude --bg` 不跟踪。此限制针对插件的会话后端，不是六键硬件本身的限制。T3/Pi 需要自己的选择会话逻辑，而非假设官方插件可以控制它们。[README][wplugin]
- 普通功能键可以配置为所在 app 的正常快捷键，Agent Keys 则是特殊 API Smart Actions。手册有 encoder、joystick、普通键的实际验收。不要把普通按键等同于 vendor Agent 事件。README 明确 Permission lights are observational；批准使用 Claude Code 原确认对话框。AgentDeck 不应接管批准或凭普通键自动授权。
- **真机记录**：[MANUAL-TESTING.md 的 Last full run][wtest] 明确 2026-12-03，Claude Code 2.1.334（CLI/Desktop）、Ghostty、Terminal、Codex Micro；所有步骤通过，唯一例外 T10 的 iTerm2 因未安装而未测试。T1–T9/D1–D9 覆盖配对、选择层、状态灯、双会话按键切换、普通键、桌面会话。记录没有给出固件、传输方式或 Creator Micro V2 当次实测结果；不能扩大为所有设备、固件及终端均通过。README 另记载 iTerm2 3.7.7 与 Ghostty 1.4.0 的终端支持验证。
- [官方 Cursor 插件][cursor] 是另一个真实受支持主机集成，支持 Codex Micro 与 Creator Micro v2 Base/Pro；同样要求 Input 运行、用户配对及批准层安装，支持 macOS/Windows Cursor Desktop，不列 MADE90。它不能单独作为 MADE90 证据。

### 3.3 无实物的官方客户端集成测试入口

**有受维护的 SDK/插件测试夹具，但没有查到官方 Input App 的虚拟硬件模式。** SDK `yarn test` 对本机独立 WebSocketServer（动态端口）测试客户端；源码 [test/input-client.test.mjs][sdktest] 覆盖授权、设备发现、`keyTriggered`、灯光、层操作、节流、重连以及错误。Claude 插件 [test/input.test.mjs][winputtest] 以模拟 Input app 服务检查配对、灯光、层确认、重连，并明确过滤不支持的设备。其 [测试手册][wtest] 特别指出自动测试不能验证真键、AppleScript 真实终端操作或真实 Claude Desktop 行为。

可以在独立进程、独立测试端口、虚构设备 ID、测试凭据中重用这种模式，验证 AgentDeck 的 SDK bridge 与逻辑事件契约；不能将 mock 连接到真正的 Input、HIVE 或 Codex，不能将测试成功解释为厂商识别了 MADE90。真实诊断入口为 SDK 自带 `yarn example devices`、`yarn example`（需真实 Input、授权，示例凭据明文存储勿用于生产）以及 Claude 插件 `/worklouder:status`、`/worklouder:setup`；只读设备枚举需有用户授权。

## 4. 独立开源主机侧集成：真 Micro 的直接 HID 控制

### 4.1 eliBenven/freemicro：支持原版的完整输入 + 写灯

[FreeMicro README][free]、[硬件能力库][freecap]、[协议观察][freeproto]、[设备源代码][freedev]、[输入桥][freebridge] 与 [selftest][freetest]，快照 `64258eb6cc33`（2026-07-27，v0.5.0，MIT）。GitHub 未归档，但最后 push 是 2026-07-27，不能称持续维护每个新固件。

- 作者 2026-07-23 在**一台原版量产 Work Louder Codex Micro，固件 v0.4.1** 上报告实际验证了全部六 Agent Keys、七动作键、旋钮、摇杆，原版专用 HID 通道的输入、状态请求响应、逐独立 Agent 键灯、底部氛围灯和按键背光。USB 与拔掉电缆的 Bluetooth 都验证；没有 MADE90 的硬件条目、记录或兼容测试。其他型号及固件版本不能据此保证。
- 这是读写用户已经连接的真设备的 macOS IOKit host 程序。原版 Codex 专用配置中，作者观察到按键不会发送普通 keyboard scancode，而是 vendor collection 事件；软件监听以产生普通快捷键。写灯不是标准键盘 RGB 通用命令。不同传输格式、设备响应和肉眼可见颜色都必须实测；系统写返回成功不足为证。
- 程序自己的 Claude hooks/状态引擎以项目目录绑定 Agent slot，选择终端，按 idle/working/waiting/done/error 更新灯；默认不接管灯，需用户启用。普通键通过合成按键输出，macOS Input Monitoring 与 Accessibility 权限分别控制读取和合成输入，后台 launchd 需要单独权限。可将会话选择语义接到 AgentDeck 而不采用全局按键注入。原版不同配置层也可能产生标准 HID：不能从“有键盘 collection”推断 Codex 专用键会产生标准事件。[协议观察][freeproto]
- 文档记录与 Codex/ChatGPT 同时访问可能导致控键/灯冲突，v0.5.0 有条件拆分所拥有的 Agent keys（[输入桥][freebridge]）。这不是安全的独占所有权保证，MADE90 初步验证应退出其他运行时控制器，遵守授权与用户选择，不争夺设备。
- 测试工具：`freemicro detect --json` 只读 HID 枚举；`doctor` 检查真实设备请求/响应；`selftest` 用合成 agent hook 事件验证状态与待发送灯消息，硬件不参与。pytest 也不接触硬件；`demo` 可无硬件展示状态。[README][free] 此为社区项目的测试接口，不是 MelGeek/Work Louder 提供的虚拟设备支持。

### 4.2 thannous/claude-codex-micro：更新固件的直接写灯与真实配置导入验证

[兼容矩阵][thcompat]、[真实 HID 测试][thproto]、[物理验收][thvalidation]、[主机传输源码][thdev]、[真实状态回放夹具][thfixtures]，快照 `6da230c40872`（2026-11-12，MIT），该仓库未归档。它把三件事分开：Input 官方导入/层配置、原版 vendor HID 动态灯、Claude 就绪状态跟踪，并非完整替代 Input 的实体键盘软件。

- 作者实测原版固件 `v0.4.1`，后复验 `v0.6.1`（2026-08-02）与 `v0.6.3`（2026-11-12、macOS 27.2 arm64）逐键实体灯。兼容矩阵记录 Input 0.17.3 的真实导出及 Input 1.1.0 的完整 profile 官方导入/导出 round trip，后者经实物读取确认旧配置及 Agent 键码仍在。新版本数据显著强于只依据 7 月 FreeMicro 单个固件的推断。
- `node-hid`、非独占打开真实设备、请求响应与通知解析、重连恢复及本地状态 watcher 都有源代码。该项目在自己测试条件下非独占方式成功打开，修正曾经 `node-hid` 无法打开的结论；FreeMicro 对其旧路径报告失败，不矛盾为所有 `node-hid` 方式都失败。macOS HID 权限及 USB/BLE 差异仍因路径和系统版本而异；不能直接移植原版匹配条件或用软件更改身份满足它。
- 普通功能键以 Input 配置的快捷键进入应用，动态 Agent 灯按会话状态映射。作者在 `v0.6.3` 目视逐键灯；状态回放真实 hook/roster 记录可重复，**但完整物理按键/快捷键/AppSense 验收 checklist 尚未完成，独立 layer 导入 round trip 未完成**。作者评级仍是 `hardware-observed`，不是 `manually-validated`。真实回放通过也不等于实体按键切换/LED 肉眼反馈已全量覆盖。[兼容矩阵][thcompat] [物理验收][thvalidation]
- `node scripts/lighting.mjs list`/`listen` 是真实接口诊断，`probe` 等灯光测试会接触硬件，应仅在确定支持协议及明确用户同意时操作。配置导入的 dry run、序列化、帧解析、灯状态函数及 hook/roster 数据回放有无硬件 tests/fixtures。测试夹具证明主机模块可独立运行，不能模拟真实 MADE90 的协议行为。
- 作者在文档中明确另一个项目是“反向路线”：修改 Codex 进程内 `node-hid`，宣告 synthetic Codex Micro 来观察 Codex 输出；不等于主机读取连接的真实设备。本文不以这类设备/进程模拟作为方案或验收标准。[HID 实测][thproto]

## 5. 兼容性证据边界

本次查询 GitHub 公共仓库最新状态及 `search/code`（在五个仓库分别搜索 `MADE90`）：`worklouder/input-kit`、`worklouder/claude-plugin`、`worklouder/cursor-plugin`、`eliBenven/freemicro`、`thannous/claude-codex-micro` 均为 0 个索引结果；进一步逐个检查上列 README、API 文档、设备过滤源码、compatibility/hardware database、硬件测试记录。**未检索到任何原版主机集成的一手来源直接确认 MADE90**。这是截至 2026-12-09 的检索结果，而不是证明厂商永远不会支持。各仓库均未归档；SDK/API 与官方插件在 12 月已有更新；FreeMicro 七月、thannous 十一月的证据各有版本时限。

| 所需验证 | 当前状况 |
|---|---|
| MADE90 官方 Codex App A1–A6 配置流程 | 文档已确认；本机尚未实测 |
| MADE90 能作为 InputKit ready device 枚举，存在正式支持的设备类型/布局 | 未确认；不修改过滤列表来冒充支持 |
| MADE90 数字区 Codex 专用键能独立发出六种可区分事件 | 未确认；不能用普通 Numpad 重放冒充 |
| MADE90 六颗键分别动态亮灯、选中槽的氛围灯跟随、可恢复配置 | 未确认；原版 Micro 的灯效实测不能覆盖 MADE90 完全不同的布局 |
| USB / 2.4G / BLE 三种传输行为、退出 HIVE/Codex 时是否可操作 | 未确认；原版资料覆盖范围各异，尤其没有 MADE90 2.4G 证据 |
| 无实体 MADE90 的受支持虚拟设备、设备级模拟器或报告 replay 入口 | 未发现；有 SDK 模拟服务、纯状态回放及普通 HID 键测试，不等价于设备级验收 |

## 6. 推荐分期与明确验收闸门

这份建议只定义设备侧 seam，T3、Claude Code、Pi 的实际生命周期及会话访问由各自 backend adapter 另行验证。

1. **M0（现在可做，纯本地）：** AgentDeck 六槽作为唯一 UI 语义，标准化事件 `slot selected` 与六槽 `idle/running/waiting/completed/error/unassigned`；会话状态不绑定具体 HID 或 SDK 格式。保留现有虚拟灯/普通键测试。使用独立 mock Input 服务测试授权、设备发现、按键去重、槽位选择、灯光命令变化、断线恢复和权限撤销；使用自己的测试身份。各 backend 可在同一测试契约下驱动虚拟灯与会话选择；默认拒绝触发运行中的权限批准。验收只签主机逻辑成功。
2. **M1（购买前问厂商）：** MelGeek/Work Louder 明确说明 MADE90 Codex 模式到底是否被 Input API 支持、适用固件/版本/传输、六键 Smart Action 映射和灯可控范围；询问官方测试硬件/支持的开发模式。若得到兼容承诺，优先试 InputKit；无承诺也只能按待验证，而非贸然发送原版消息。购买后先验证 MelGeek 官方流程作基线。
3. **M2（实物、只读优先）：** 记录同一实物各模式/传输的系统枚举信息、固件和 Input 版本。在用户授权、Input 正常运行情况下调用只读发现接口，看真实 ready device 是否存在、类型/可用布局是否受支持。重新连接后重做，验证设备选择准确，不以厂商产品名称为唯一依据。若不支持，应明确记录“不支持/未确认”，不要伪造标识、修改厂商 app 或绕过其授权。
4. **M3（仅兼容已确认的真实 Input device）：** 经用户批准为单独测试配置添加六个自己的 API Smart Actions（保持正常层可恢复），验证 A1–A6 逐键事件、重复/按下释放与实际槽切换；用只读状态/安全会话选择先联调 T3、Claude Code、Pi。状态灯单项验证六键独立颜色、选中槽氛围灯（如果 API 真支持）、实际可见性与恢复、延迟和多客户端干扰。API ACK 不是实体 LED 验收。未实现氛围灯不得标记完整通过。
5. **M4（只有在厂商支持直接接口或获得明确的真实设备运行时规范后才启动）：** 如果 Input 路径不可用而实物有合法、文档化可读取的 Agent 输入接口，则以真实模式和传输为准建立独立 HID adapter；先只读键事件观察，形成经确认的样本和回放测试；仅在确认支持的灯光协议后，以明确用户授权执行小范围可见写灯及恢复。参考 FreeMicro/thannous 的分层、节流、错误语义和测试方法，不盲发原版指令、不改固件、不模拟生产身份、不探测未知写操作。无正式契约/真实设备观察则保持阻塞。
6. **M5（无法满足 M2–M4）：** 回退 Standard 模式普通快捷键 + 虚拟 LED 的可交付路径，明确不属于原生 Codex 模式实体 LED 支持。若主要购买动机是完整六键实体反馈，而不是普通键盘，当前证据不足以推荐仅凭 Codex 宣传购买 MADE90。若硬件选择不限定 MADE90，原版 Codex Micro 至少已有官方 SDK/Claude 插件真机证据，可作为独立对照设备；T3/Pi 仍需自己的适配测试。

最终完整验收必须由真实 MADE90（或厂商明确提供并支持这一契约的测试硬件）完成三项：六键能独立Select、六路状态灯/目标氛围灯可实际观察、普通键盘工作且退出可恢复。不要以 SDK mock、真实 Codex Micro 的第三方证据或 Standard 键回放作为三项全部通过的替代。

## 一手资料索引

- MelGeek 与 OpenAI：[官方 Codex 指南][guide]、[原版产品详情][oai]。
- Work Louder 官方 SDK v0.5.0 快照：[README][sdk]、[API][api]、[类型][contracts]、[客户端测试][sdktest]。
- Work Louder 官方 Claude Code 插件 v1.3.0 快照：[README][wplugin]、[设备过滤/事件与灯源码][wdevice]、[架构][warch]、[真机记录与验收][wtest]、[模拟 Input 测试][winputtest]；[官方 Cursor 插件][cursor]。
- FreeMicro 独立项目：[README][free]、[能力库][freecap]、[作者协议观测][freeproto]、[真实设备访问][freedev]、[普通输入桥接][freebridge]、[无硬件 selftest][freetest]。
- thannous 独立项目：[兼容矩阵][thcompat]、[作者协议/实物测量][thproto]、[物理验收流程][thvalidation]、[主机 HID][thdev]、[真实会话录制夹具][thfixtures]。

[guide]: https://codexguide.melgeek.cn/
[oai]: https://openai.com/supply/co-lab/work-louder/
[sdk]: https://github.com/worklouder/input-kit/blob/193eabc58b2fc43e4ff356f974fccc8455e3d2bf/README.md
[api]: https://github.com/worklouder/input-kit/blob/193eabc58b2fc43e4ff356f974fccc8455e3d2bf/docs/API.md
[contracts]: https://github.com/worklouder/input-kit/blob/193eabc58b2fc43e4ff356f974fccc8455e3d2bf/src/contracts.ts
[sdktest]: https://github.com/worklouder/input-kit/blob/193eabc58b2fc43e4ff356f974fccc8455e3d2bf/test/input-client.test.mjs
[wplugin]: https://github.com/worklouder/claude-plugin/blob/14a3ea9c73ec6dbff50d97695a3f45d90400b91f/README.md
[wdevice]: https://github.com/worklouder/claude-plugin/blob/14a3ea9c73ec6dbff50d97695a3f45d90400b91f/src/device/device.mjs
[warch]: https://github.com/worklouder/claude-plugin/blob/14a3ea9c73ec6dbff50d97695a3f45d90400b91f/docs/ARCHITECTURE.md
[wtest]: https://github.com/worklouder/claude-plugin/blob/14a3ea9c73ec6dbff50d97695a3f45d90400b91f/docs/MANUAL-TESTING.md#last-full-run
[winputtest]: https://github.com/worklouder/claude-plugin/blob/14a3ea9c73ec6dbff50d97695a3f45d90400b91f/test/input.test.mjs
[cursor]: https://github.com/worklouder/cursor-plugin/blob/c2ccf7430d8e20c3d748f65ede576fe00af07552/README.md
[free]: https://github.com/eliBenven/freemicro/blob/64258eb6cc3312a43f9f9f86d87e55e0b609ccc5/README.md
[freecap]: https://github.com/eliBenven/freemicro/blob/64258eb6cc3312a43f9f9f86d87e55e0b609ccc5/hardware/capabilities.json
[freeproto]: https://github.com/eliBenven/freemicro/blob/64258eb6cc3312a43f9f9f86d87e55e0b609ccc5/docs/PROTOCOL.md
[freedev]: https://github.com/eliBenven/freemicro/blob/64258eb6cc3312a43f9f9f86d87e55e0b609ccc5/src/freemicro/device/codex_micro.py
[freebridge]: https://github.com/eliBenven/freemicro/blob/64258eb6cc3312a43f9f9f86d87e55e0b609ccc5/src/freemicro/input/bridge.py
[freetest]: https://github.com/eliBenven/freemicro/blob/64258eb6cc3312a43f9f9f86d87e55e0b609ccc5/src/freemicro/selftest.py
[thcompat]: https://github.com/thannous/claude-codex-micro/blob/6da230c408724c860e2c9c4a3c832b62384ae43b/docs/compatibility.md
[thproto]: https://github.com/thannous/claude-codex-micro/blob/6da230c408724c860e2c9c4a3c832b62384ae43b/docs/research/hid-lighting-protocol.md
[thvalidation]: https://github.com/thannous/claude-codex-micro/blob/6da230c408724c860e2c9c4a3c832b62384ae43b/docs/hardware-validation.md
[thdev]: https://github.com/thannous/claude-codex-micro/blob/6da230c408724c860e2c9c4a3c832b62384ae43b/scripts/lib/hid-device.mjs
[thfixtures]: https://github.com/thannous/claude-codex-micro/blob/6da230c408724c860e2c9c4a3c832b62384ae43b/tests/fixtures/thread-status/README.md
