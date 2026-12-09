# MADE90 / HIVE 按键信号与无实物测试：补充调查

调查日期：2026-12-09。本篇承接 [MADE90 / HIVE 集成调查](made90-hive-research.md)，仅讨论普通按键输入及测试夹具（fixture），不研究灯光写入、固件、厂商设备身份模拟。本次通过正常 HTTPS GET 静态读取官方网页发布的 JS、JSON 及官方规范；未执行下载的客户端、未连实物、未向设备发送报告、未向 HIVE 或 Codex 注入内部事件，也没有做过真实的 HIVE 接收验收。

## 1. 结论：可以共享普通键事件，但不能目前声称共享 MADE90 原生报告

有一个前次调查未区分清楚的官方功能：**HIVE 网页有通用键盘测试工具（Keystroke analyze / Keyboard test），其公开实现监听浏览器正常的键盘事件。** 因此，不购买 MADE90 也有望在该工具和 AgentDeck 中分别观察同一组标准数字区按键。这里的“识别”指识别普通键事件，而不是识别 MADE90 产品、进入其 Codex 模式或识别 Codex Micro A1–A6。

| 验收对象 | 无实物可行性 | 证据等级 |
|---|---|---|
| AgentDeck 对 A1–A6 的逻辑选择、释放、重复、断连等 | 可以本地确定性测试 | 仓库自有模拟器逻辑；不代表厂商协议 |
| HIVE 通用键盘测试显示数字区 1–6 的按下/释放 | 可通过正常键盘输入尝试；不需要假装是 MADE90 | 已核实官方工具存在及浏览器事件路径；尚未运行验收 |
| AgentDeck 与 HIVE 通用工具消费同一组标准键输入 | 有明确的标准语义，可构建测试 | 需有正常事件来源并分别实测；未验证同一次输入送达两端 |
| HIVE 将无实物测试设备认作 MADE90 | 无已确认的公开、受支持方法 | 有 UI Demo 和内部 UI E2E 代码，均不构成外部虚拟 MADE90 接口 |
| HIVE、AgentDeck 与 Codex 识别同一原生 A1–A6 runtime report | 当前无法验证 | 官方配置编码不是运行时报告；未找到原生报告定义及支持的测试入口 |

**建议先做“标准键事件共用夹具”这一可独立验收的里程碑；原生 MADE90/Codex 联调保留为阻塞项。** 两者不能用一个模拟成功的截图代替。

## 2. 厂商的三层数据必须分开

### 2.1 HIVE 配置层：公开数据中确有 A1–A6 编码，但不是按键报告

[MelGeek Codex 模式指南][codex-guide]要求连接 MADE90、HIVE 已识别设备、安装 HIVE 桌面端和 Codex App。HIVE 的超控岛将物理键映射为 Codex Micro 功能，之后在 Codex App 设置逻辑功能的动作。出厂数字区 1–6 对应 Agent 1–6（键位图见前篇）。[Super Dock UI][dock] 中 A1–A6 是选择器标签；可见 `key_info`、`func_id`、`code`、`key_arg` 等配置对象字段。

本次新增直接证据：[HIVE 公开通用键码表][keycodes] 的 JSON 中，`key_code_default.key` 有普通数字区键记录（`keywords`、`name`、`type`、`stype`、`code` 等）。不同 `type`/`stype` 的记录也分别表示普通键和 A1–A6 功能。A1–A6 的配置条目确有各自编号；同一文件的 `use_old_num` 中还存在同名但编码相同的旧占位条目。这说明**按标签找出的数字只有在其配置对象的上下文中才有意义**。它不是从设备采集的 HID 输入数据，不定义 report ID、字段宽度、字节顺序、按下/释放、连接握手或兼容性。即使 A1 编号恰好为 1，也不能据此断言按下 A1 会发出字节 1、数字键 1 或某一 Codex Micro 报文。不要把这些配置值拼成运行时报告发送。

### 2.2 HIVE 普通键测试层：有可核实的通用事件路径

- [MelGeek HIVE Driver Guide][hive-guide] 的 DKS 演示明确指引 `[Home] > [Tool] > [Keystroke analyze]` 检查按键行为。指南展示真实键盘功能测试，不是虚拟设备开发文档。
- [HIVE Web 主模块][main] 的普通 Tools 导航加载 [Tool UI][tool]；[工具公开元数据][tool-meta] 标识 `kbtester`。UI 表格显示字符、状态、时间、间隔、计数、Key Code、VK、Scan Code；后面若干字段缺失时显示 `—`。工具消费的是桥接后的**显示用键事件记录**，不是直接展示 USB 报告原文。
- [公开 Web 键事件适配模块][legacy] 有普通网页 `window` 的 `keydown` / `keyup` 监听，键盘测试工具在正常打开/关闭时启用/释放监听。可看到基于 `KeyboardEvent.code` 规范化旧 `keyCode` 的规则：`Numpad0`–`Numpad9` 对应 `96+n`，F1–F24 对应 `111+n`。这支持标准键盘事件路径的判断，并不意味着厂商保证这些内部实现稳定或对第三方开放。
- [测试工具通用布局][tester-layout]（US 等布局）和 [测试工具按键分类][tester-keys] 列出普通数字区键 `1_End`、`2_↓`、`3_PgDn`、`4_←`、`5`、`6_→`。这组普通键有明确的显示依据；后者的功能键列表仅列 F1–F12，所以即使适配模块能规范化 F13–F18，也未证明通用键盘图可以显示这六个额外功能键。
- 桌面端方面，[主模块][main] 中出现键盘测试所需 macOS Input Monitoring、阻止键输入需 Accessibility 的提示。只证明 UI 有这些权限提示，未检查桌面原生实现。普通桌面事件是否由该工具消费、与网页版是否完全等价，仍需在正常用户授权下分别测试；本次不安装客户端、不要求关闭保护、不主动启用按键拦截。

浏览器的普通键事件与 WebHID 是两件事：[Chrome 的 WebHID 说明][webhid]明确 Generic Keyboard 等受保护 top-level collection 的报告不能让网站读取/写入，即使用户选择了设备。正常的 DOM 键盘事件并不等于绕过这项限制，也不识别实体来源。上述公开静态代码支持 HIVE 从正常浏览器按键中进行通用分析，**不支持将键测试内部记录接口视为可由外部提交的 API**。

### 2.3 Codex 运行层：仍无 MADE90 原生事件契约

[官方 Codex 指南][codex-guide] 的“已连接且 HIVE 识别”与 Codex App 中实际接收 A1–A6 是两次不同的验收。原版 [OpenAI × Work Louder Codex Micro][micro] 是另一硬件产品。[Work Louder 官方 Cursor 集成][cursor] 用 Work Louder Input（本地服务、配对授权）连接其设备，列出的支持设备是 Codex Micro、Creator Micro v2 Base/Pro，没有 MADE90 或无设备测试方案。不能把该 SDK、协议或原版设备身份视为 MADE90 运行契约。

目前未核实：MADE90 在 Codex 模式的运行时报告样例、描述符、精确按键事件编码、模式及传输差异、Codex App 的测试入口，及是否能在 HIVE/Codex App 都不运行时观察原生六键。即使 HIVE 的通用键测试能显示 `Numpad1`，也不能推导原生 A1 会产生该标准键。

## 3. Demo Mode 与“开发测试模式”不是一个承诺

[HIVE Web 主模块][main] 中明确出现 `Demo Mode`、`Exit Demo` 和 `Demo Device`；普通欢迎界面的按钮有切换演示列表的逻辑。进一步核实该普通演示分支加载官方 [made68pro.json 示例配置][demo-config]，标记为 example device，数据包含 `Common`、`KeyColor`、`KeyFunc`、`KeyPerf`、`KeyValue`、`Settings`、`Theme`、`CfgCodeLayout`，型号为 MADE68 Pro。它是**配置 UI 的样例数据**，没有证据表明普通 Demo 列表提供 MADE90、系统 HID 设备或可接收独立按键报告的虚拟设备。尚未运行普通 Demo 界面确认显示效果。

另有公开发布的 [E2E 演示规格模块][e2e-demo]，主模块将 Playwright UI 测试分支与普通示例加载分开。静态内容确实包括 MADE90 的演示规格，采用 `Common`、`Settings`、`KeyColor`、`CfgCodeLayout` 等数据，并非键按下/释放的报告录制。**所以只能确认厂商内部的 UI E2E / 配置 fixture 存在**，不能将其视为官方支持用户使用的开发模式，亦不能证明其能产生物理 HID 事件、被 Codex App 识别或接收同一外部按键流。没有尝试启用内部测试分支、调用内部桥接或替换任何设备记录。

检索范围：国内外官方指南、FAQ、下载中心、Codex 指南、公开网页资源及其明确加载的静态资源、Work Louder 官方集成，以及 `HIVE SDK / API / developer / demo / virtual device / 虚拟设备 / 无硬件测试` 等关键词。**截至调查日，未发现对外文档化、受厂商支持的 MADE90 虚拟输入、设备级 fixture 导入、外部报告回放或本地开发套件。** 这是检索边界内的结论，不是厂商书面声明不存在。应向厂商索要支持的测试入口，而不是将内部 UI 测试实现误当外部协议。

## 4. 建议的共享 fixture：标准事件，明确来源

先选择通用数字区键，因为 HIVE 的官方 tester 布局直接包含这些键。以下表格是**标准普通键**，不是 MADE90 原生 A1–A6 报文。USB Usage 由 [USB-IF HID Usage Tables][hut] 与 [Apple 的公开 IOHIDUsageTables.h][apple-usages]（也核对了本机 macOS SDK 同名头文件）定义；DOM `code` 是 [W3C UI Events KeyboardEvent code Values][uievents] 的物理位置标识；HIVE Web 的旧 keyCode 规范化值来自其 [公开 Web 键事件适配模块][legacy]，中文名称/布局来自 [公开键码表][keycodes] 和 [tester 按键分类][tester-keys]。三列数字属于不同命名空间。

| 测试键位置 | USB Usage Page / Usage | DOM `code` | HIVE Web 规范化旧 `keyCode` | 测试中约定的 AgentDeck 动作（非厂商协议） |
|---|---|---|---|---|
| 数字区 1 / End | `0x07 / 0x59` | `Numpad1` | 97 | 选择槽 1 |
| 数字区 2 / Down | `0x07 / 0x5A` | `Numpad2` | 98 | 选择槽 2 |
| 数字区 3 / Page Down | `0x07 / 0x5B` | `Numpad3` | 99 | 选择槽 3 |
| 数字区 4 / Left | `0x07 / 0x5C` | `Numpad4` | 100 | 选择槽 4 |
| 数字区 5 | `0x07 / 0x5D` | `Numpad5` | 101 | 选择槽 5 |
| 数字区 6 / Right | `0x07 / 0x5E` | `Numpad6` | 102 | 选择槽 6 |

`code` 不等同于按键输出文字 `key`（受布局/Num Lock 影响），也不等同 macOS virtual keycode 或扫描码。Usage 是一个标准语义字段，**不是一份输入 report**；报告如何承载 usage 由该设备的描述符单独定义。

建议将同一份自有、确定性测试事件序列版本化，例如 `standard-keypad-v1`，仅记录：`sequence`、`code`、`phase`（down/up），可选 `repeat`、`offsetMs`，另有独立 expected 槽位选择结果。基础序列是上述 1…6 每键按下、释放各一次；扩展序列包含持键重复、重新按下以及对非测试键不触发。**不加虚构 VID/PID、序列号、reportID、十六进制包或厂商原生事件字段。** 此 schema 为 AgentDeck 的测试契约提案，不是声称 HIVE 有此 JSON 导入接口。

夹具的来源标记应明确区分：

- `standard-keypad-v1`：公开标准键位及官方公开 tester 证据支持的测试语义，合成事件顺序（不是硬件采集、不是厂商提供的 fixture）。保留输入序列、标准引用、预期与实际结果；未来生成文件应该记录版本/哈希。
- `agentdeck-logical-v1`：本项目的 `Made90Simulator.Signal`/`DeckInput`；可通过 adapter 把标准事件映射为 `.agent(0…5)`。测试动作是约定绑定，不能称为 HIVE 兼容原生报告。
- `vendor-runtime`：暂不存在。只有经过厂商明确支持的规范/测试 SDK、厂商提供有来源的原生样例，或日后合法采集的真实测试报告才能创建；记录版本、传输、模式、字段定义、采集条件及授权。不把演示配置或通用键码表冒充为原生样例。

## 5. 本机无实物测试路径与验收判据

### A. 当前即可做：纯软件逻辑

仓库 `Sources/Made90Simulator.swift` 的 `Signal` 有 `connected`、`disconnected`、`keyDown(Key)`、`keyUp(Key)`；`handle` 将按住时的重复 down 去重，断开时清理持键，`Sources/Models.swift` 的 `DeckInput`/`DeckFrame` 是设备无关边界。推荐把上节自有 fixture 交给自有 adapter/模拟器测试——每键选择槽一次、up 不执行动作、重复 down 不重复执行、重新按下可触发、断开忽略输入、重连正确。这个测试可覆盖 AgentDeck/T3 槽位链路，但当前模拟器的成功本身并不证明 HIVE 接收。使用 T3 测试会话或命令 mock，仅选槽/观察状态，不让测试按键发送真实命令或自动批准请求。

### B. 通用标准键盘互操作测试：有官方 OS 路径，但有前置条件

Apple [Creating virtual devices][apple-virtual] 明确说明虚拟 HID 是软件实现的设备，系统将其视为外设，可在无需物理设备情况下测试 app 间通信；[HIDVirtualDevice][apple-apiref] 的 Apple API 元数据显示 macOS 15.0 起可用。Apple 另有 [Virtual HID Device entitlement][apple-entitlement]（布尔权限）。因此，可考虑经正常权限及签名批准的**自有通用测试键盘**，使用标准键盘用途且仅在测试窗口输出选择好的普通键事件；这不是厂商虚拟设备。不能假设获得权限或 macOS 14 目标可直接使用该 API，亦不要求 root、关闭系统保护或使用生产设备身份。本调查未创建或运行虚拟设备。

建议在具备授权的情况下验证以下两种观察（未来实验方案，不是本次结果）：

1. 在 Chrome/Edge 正常访问 HIVE，使用官方 Tools → Keyboard test（不进入设备配对、不需要注册/冒充 MADE90）。使普通测试键盘按 `standard-keypad-v1` 提供输入；只记录专用测试键序列和 UI 显示的字符、press/release、可用 key code。预期每个数字区键可区分且顺序相同，普通测试工具不应该要求模拟假的 MADE90 连接。是否能在未配对状态访问该工具仍需 UI 实测。
2. 在 AgentDeck 中以自己的键盘 adapter（或明确开启的测试模式）观察同一标准输入来源；映射至选槽，不消费普通键入内容作为日志。与 HIVE 分别对照 fixture 的序列/按下释放（HIVE 可能呈现重复，AgentDeck 应消除副作用）。当前全局快捷键是组合键，不能把其已有测试当作已实现的裸 Numpad 入口。如果两端焦点、事件权限或全局监听互斥，则从同一份 fixture 进行两次正常回放，并注明这是两次观察而非同一次输入同时送达。
3. 在不使用系统虚拟设备时仍可做纯软件 A 项；如果已有普通数字区键盘，也可手动输入同样序列，但不是完全无硬件。不能因缺少 Apple entitlement 或 HIVE 工具不可访问就走关闭系统保护、修改厂商程序、伪造设备列表或调用非公开事件桥的路线。

只有实际对照通过后，才能称 **“同一标准键事件序列被 HIVE 通用键测试及 AgentDeck 识别”**。不能称 “HIVE 已识别虚拟 MADE90” 或 “Codex Micro 兼容协议通过”。另外标准键在未绑定具体设备时可能来自其他键盘；AgentDeck 应默认关闭此专用测试映射，避免普通数字区输入被当作控制命令。

### C. 强验收仍阻塞：无实物且必须是真正 MADE90/Codex 原生契约

向 [MelGeek 官方支持][support] 询问（仅建议，未联系）：

- 能否提供公开支持的 MADE90 测试设备模式/模拟器，使用厂商明确分配的测试身份、无需生产身份；能否公开使用，以及分别支持 HIVE Web、桌面客户端和 Codex App 的哪一种？
- 是否有官方可回放的已知按键按下/释放 fixture（至少 A1–A6），含明确模式、固件版本、接口与报文/逻辑事件 schema、预期结果、许可及正式测试入口？
- 是否提供第三方合法读取 A1–A6 的文档化接口，或由 Work Louder Input 明确接入 MADE90 的官方 SDK？如果仅支持标准键重映射，则能否确认数字区键配置持久化与关闭 HIVE 后的行为？

如果厂商提供受支持的测试 harness，则用同一份厂商 fixture、正常配置和外部接口，分别验证 HIVE 的真实设备级识别、Codex 的 A1–A6 动作识别（如适用）、AgentDeck 的槽位选择，并记录每层明确结果。否则“原生同一 fixture 在 HIVE 与 AgentDeck 都被识别”仍应标为 **BLOCKED / 未验证**，不猜协议、不冒充生产设备、不向未知报告写数据。

## 6. 原始资料与静态证据快照

以下都是官方一方资料，2026-12-09 查阅。公开发布的压缩资源可能更新；以下 SHA-256 可辅助复核本次实际静态字节，不构成厂商的规范版本或签名。未将下载的代码写入项目。

| 公开静态资源 | SHA-256 |
|---|---|
| [主 JS][main] | `8009b795a6c595637afa9539f7ef139258e8b1d076850c64e395a299b5dfd108` |
| [Super Dock UI][dock] | `2a1c6cd85a02904a5a94db3e92ed0aa247f064244c8f4051d0b04e3c4808a47e` |
| [Tool UI][tool] | `5ef07d48fd9c896fcf5e12a1de06b0691ce32dde5ffe68a58563c444f9652d9e` |
| [Web 键事件适配][legacy] | `02d98ac0b8c1d76313817291dfb00c34eab10f394081466d94fd1429ddd7bd7a` |
| [通用键码表][keycodes] | `495597064c7c82205a1c760a9789017d846ab6a2a262b13b35751ac9a15d2078` |
| [测试布局][tester-layout] | `a8b4276134d08ce444959af46b1a96bbb85aa6ba7419255e18170eb705a64ebe` |
| [测试按键分类][tester-keys] | `2bcd59e43a9e32573ad2517faddaa4c6edc6e9cb578c96e486345c7f50755eda` |
| [普通 Demo 配置][demo-config] | `f71a8690b899e8a80691a5a15d9c3de056f1cf649c6aa2a2ed7622b4ecde85a6` |
| [E2E UI 演示规格][e2e-demo] | `796d325134bf508e54f3ed3e91eca06ac99d7c904092cc0996d57b04065c759f` |

[codex-guide]: https://codexguide.melgeek.cn/ "MelGeek Codex 模式使用指南"
[hive-guide]: https://www.melgeek.com/pages/hive-driver-guide "MelGeek 官方 HIVE Driver Guide"
[main]: https://hive.melgeek.com/assets/index-_h9vCq66.js "HIVE Web 公开主模块"
[dock]: https://hive.melgeek.com/assets/KBDevSuperDock-DyOUZ6h2.js "Super Dock 映射 UI"
[tool]: https://hive.melgeek.com/assets/Tool-Ac1QkYCk.js "HIVE Web 公开工具 UI"
[tool-meta]: https://hive.melgeek.com/extends/KeyboardTester/info.json "键盘测试工具元数据"
[legacy]: https://hive.melgeek.com/assets/legacy-zH2fXCj7.js "HIVE Web 键事件适配模块"
[keycodes]: https://hive.melgeek.com/default/devices/kb_keycode.json "通用键码配置数据"
[tester-layout]: https://hive.melgeek.com/extends/KeyboardTester/kbtester_common.json "测试工具通用布局"
[tester-keys]: https://hive.melgeek.com/extends/KeyboardTester/kbtester_keycode.json "测试工具按键分类"
[demo-config]: https://hive.melgeek.com/default/example/made68pro.json "普通 Demo 示例配置"
[e2e-demo]: https://hive.melgeek.com/assets/e2eDemoDeviceSpecs-V-2T09oy.js "公开资源中的厂商 UI E2E 模块；非对外契约"
[webhid]: https://developer.chrome.com/docs/capabilities/hid "Chrome WebHID：受保护集合及权限"
[micro]: https://openai.com/supply/co-lab/work-louder/ "OpenAI 与 Work Louder 原版 Codex Micro"
[cursor]: https://github.com/worklouder/cursor-plugin "Work Louder 官方 Cursor 集成"
[hut]: https://www.usb.org/document-library/hid-usage-tables-17 "USB-IF HID Usage Tables 1.7"
[apple-usages]: https://github.com/apple-oss-distributions/IOHIDFamily/blob/main/IOHIDFamily/IOHIDUsageTables.h "Apple 官方发布 HID Usage 常量"
[uievents]: https://www.w3.org/TR/uievents-code/ "W3C UI Events KeyboardEvent code Values"
[apple-virtual]: https://developer.apple.com/documentation/CoreHID/CreatingVirtualDevices "Apple 创建虚拟 HID 设备用于测试开发"
[apple-apiref]: https://developer.apple.com/documentation/corehid/hidvirtualdevice "Apple HIDVirtualDevice API；Apple 官方文档数据标明 macOS 15.0 起"
[apple-entitlement]: https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.hid.virtual.device "Apple Virtual HID Device entitlement"
[support]: https://www.melgeek.com/pages/support "MelGeek 官方支持入口"

## 7. 后续实际验收（2026-12-09）

静态调查完成后，在 [HIVE 官方网页](https://hive.melgeek.com/) 正常打开 `Tool → Keyboard test`。无需登录、配对或连接 MADE90。浏览器普通按键自动化输入，不修改网页代码、不启用内部分支，不访问 WebHID 设备或模拟设备身份。

- 数字区 `Numpad1…6` 测试仅得到 5 个不同键和 5 次按键计数；UI 显示 `End`、`PgDn`、左右方向等导航语义，`Numpad5` 没有计入。本次尝试 `Shift+Numpad1` 显示普通数字 `0x1e`，`NumLock` 后 `Numpad1` 仍显示 End `0x4D`。因此没有完成标准数字区六键验收，不能推断这是 MADE90 行为或确认 tester 能区分真实小键盘来源。
- 改用普通上排 `1…6`，HIVE 显示 `Keycode Count=6`、`Keystroke Count=6`、`Max Input=1`。六个键的 UI `Key code` 分别为 `0x1e`、`0x1f`、`0x20`、`0x21`、`0x22`、`0x23`，都有 `press` 与 `release` 行（因表格滚动，另外重新输入前三键核对）。这些是 UI 显示值，不是原生 A1–A6 报告。
- 将观察值和顺序手工转录为 [共享普通键样本](../Tests/Fixtures/hive-keyboard-tester-top-row-v1.json)，格式为本项目的 `agentdeck.hive-keyboard-tester.v1`。AgentDeck 回放 adapter 将这六个 code 显式映射为测试槽位 A1–A6；不采集全局裸数字键，也拒绝导航键。接入/拔出事件由回放 adapter 合成，与 HIVE UI 无关。
- 自动化测试使用同一文件，通过六个有会话的槽位验证 `A1…A6` 均只触发一次、选中槽位正确、无命令草稿；真实 T3 只读回放成功读取 1 个会话（0 读取错误），六个逻辑输入均被接受，只有槽位 1 有会话，其他空槽不改变选择，未创建草稿或发送命令。构建与全部测试通过。

重现 AgentDeck 侧：

```sh
./build.sh
./test.sh
./dist/AgentDeck.app/Contents/MacOS/AgentDeck --replay-signals Tests/Fixtures/hive-keyboard-tester-top-row-v1.json --project /path/to/project
```

结论：**HIVE 通用普通键 UI → 人工转录同一事件序列 → AgentDeck → T3 只读回放**已实测通过。并非实时 HIVE 事件转发，也非设备级识别；真实 MADE90 Codex 原生协议、数字区六键、实体 RGB 和无实物厂商测试入口仍未验证。

## 8. 官方 Demo 实测与桌面安装包检查（2026-12-09）

- 从 HIVE 官方网页首页正常点击 `Demo Mode`，显示唯一可选演示设备 `MADE68PRO`，随后退出演示。此结果验证第 3 节的静态观察：公开演示模式未提供 MADE90。未启用内部测试分支。
- 正常访问前篇调查记录的 [官方 macOS 安装包下载入口](https://download.melgeek.cn/d/0e101576-c6b6-49b0-817f-4067e7f28100)，返回下载跳转页面，页面指定 `MelGeekHive_2.1.12.pkg`。对页面公开提供的临时下载链接进行普通 HEAD 和 GET 均返回 HTTP 403；未获取安装包、未绕过拒绝、未执行安装器。本机应用目录中也未找到 HIVE/MelGeek 客户端。因此桌面客户端的实际二进制通信实现暂不可静态检查；如取得正常渠道下载的原始安装包，可先核查签名并在隔离目录静态阅读资源。
