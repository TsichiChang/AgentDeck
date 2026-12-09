# MADE90 / HIVE Web 实现调查：普通配置、按键事件与灯光

调查日期：2026-12-09。承接 [集成可行性调查](made90-hive-research.md) 与 [信号及测试夹具调查](made90-signal-research.md)。本篇专注 HIVE 官方网页实际发布的 JS、WASM、普通静态配置 JSON，以及官方指南。通过正常 HTTPS GET 下载明确引用的公开资源到独立临时目录；只做文本、JSON、二进制字符串的静态观察，不实例化 WASM、不执行 JS、不运行安装包、不请求设备、不发送 HID 报告、不测试内部接口。桌面原生可执行程序不在本篇范围内。文件哈希见末尾。

## 1. 核心结论

HIVE 的产品支持并非只有 UI 文案：**Web 端有真正的 WASM 设备配置核心、WebHID 输入回调与输出传输桥；MADE90 页面也有实际键位和灯光配置的读取、编辑、回读路径。** 但是，现有证据支持的是「配置这把键盘」和「设置 选中 Agent 的灯光跟随选项」，不是「HIVE 能消费六键原生运行时报告、向六键实时推送任意状态」。这两条业务路径必须分开。

| 问题 | 结论与证据等级 |
|---|---|
| HIVE 真的支持 MADE90 设备配置吗？ | 是。官方公开主模块、专用设备页、Super Dock、专用机械键盘灯光模块及 WASM 核心一致存在对应逻辑；仅静态实现已确认。 |
| 能取得真实设备识别信息吗？ | 确认型号别名、候选识别规则、设备/接收器关系；实际生产设备 PID、各传输和模式的描述符仍未获得。不能从演示规格推定。 |
| 六个 Agent 功能是普通键码吗？ | 否。A1–A6 与普通键是不同类别的配置记录。没有经过验证的 A1–A6 runtime report 样例。 |
| HIVE 普通键工具是如何读键的？ | 正常 DOM 按键事件 → 键盘测试 WASM → 标准化事件记录 → tester UI。网页内部也有厂商配置用 HID 传输桥，但没有证据证明普通键测试是靠它获取原生 A1–A6。 |
| 普通灯效能否配置？ | 静态实现支持区域灯效、动态灯效参数、键灯与灯效选择，以及颜色数据回读；不等于提供第三方实时六键 RGB API。 |
| Codex 状态灯如何在 HIVE 中设置？ | 有专门的 Agent 跟随开关与目标逻辑键配置，WASM 核心有相应字段；未定位到接收 Codex 状态并实时输出 A1–A6 灯的独立 Web 业务路径。 |
| 无硬件真正的 MADE90 开发测试接口？ | 普通 Demo 是 MADE68 Pro 配置样例；另有厂商内部 UI E2E 演示规格。未找到对外支持的 MADE90 虚拟设备、运行时 fixture、报告回放或 SDK。 |

因此，无实物条件下可以继续使用 [普通键 fixture](../Tests/Fixtures/hive-keyboard-tester-top-row-v1.json) 验证 AgentDeck 自己的输入边界，也可独立模拟六槽灯状态；无法以此验收 MADE90 原生信号或实体状态灯。

## 2. Web 客户端不是纯 UI：实际实现分层

从 [HIVE 官方入口][web] 引用的 [主模块][main]、[运行时适配模块][legacy] 可追踪到三个实际发布的 WebAssembly 文件：

| 资源 | 观察到的作用 / 证据 |
|---|---|
| [mghive_core_bg-SAz1t3fm.wasm][core] | 设备配置核心。其静态可见字符串含 `made90`、`made_dongle`、`get_code_info`、`get_led_info`、`get_func_info` 及对应设置类名称，包含 `ai_multi_btn`、`ai_mode_info`、`ai_effect` 相关错误标签和跟随灯字段。 |
| [service_core_bg-ClnCuuoO.wasm][service] | 另一个服务核心，公开 JS 源明确加载。字符串有通用资源、灯效配置类别；未在此定位 MADE90 专属业务或 Codex 运行时事件。 |
| [keyboard_tester_bg-BsJDi8Z0.wasm][testerwasm] | 键盘测试独立核心。公开 JS 的键盘测试生命周期操作加载它和三个普通键配置文件；WASM 内可见浏览器 `onkeydown`/`onkeyup` 绑定、`kb_keycode.json`、`kbtester_common.json`、`sys_code` 等。 |

[运行时适配模块][legacy] 的 WASM 绑定具有 WebHID `HIDDevice.oninputreport`、`HIDDevice.sendReport`，也具备普通 `Window.onkeydown`/`onkeyup` 绑定（搜索 `__wbg_set_oninputreport`、`__wbg_sendReport`、`__wbg_set_onkeydown`）。WebHID 绑定是实际传输代码，而不仅仅是设备选择按钮。该模块也有原厂桌面服务的适配分支和 WebHID 回退路径，说明普通 UI 并不一直由同一个底层实现执行。它们是内部实现细节，并非对外 IPC/API 文档；本调查没有调用内部服务。

静态字符串可用于定位逻辑/数据类别，但无法单独证明 WASM 的控制流、每个 HID 报告的语义、数据包格式或实际设备成功返回。以下 JS 的读取和写入名称是为辨别配置层与运行层而引用的静态证据，**不是供第三方调用的接口说明**。

## 3. 真正的 MADE90 设备元数据：已知与未知

- [主模块][main] 中 `Mi` 函数是 MADE90 专用候选匹配：对候选厂商 ID（十进制 `1046` / `14420`）使用 `made\s*90` 产品名称匹配，或与当前已识别 MADE90 设备记录中的 `pid` / `sub_pid` 比较。结合 `navigator.hid.requestDevice`、`navigator.hid.getDevices` 的普通授权路径，以及设备集合的连接与断开监听，表明客户端使用真实 WebHID 对象和动态设备记录。两个候选 VID 不是绑定到单个 MADE90 设备的校准值。
- [设备版本模块][version] 的 `isMade90UiDevice`、`isMade90DongleDevice`、`reconcileMade90Devices` 等辅助函数明确区分 `made90` 与 `made_dongle`；[MADE90 设备页][device] 包含 Standard/Codex 配置状态预读取、重连后再读取。核心 WASM 的静态字符串也包含两型号标识，不只是网页翻译中的标签。
- [通用键盘配置][common] 与 [通用键码配置][keycodes] 是确实存在的公开静态 JSON；它们不是一份指定实际 MADE90 VID/PID、USB report descriptor 的硬件数据表。两份 JSON 内均未找到名为 `made90` / `made_dongle` 的设备记录。
- [官方支持页][product] 列有 MADE90 固件 V1.0.6（2026/11/27）；[官方 Codex 配置指南][guide] 规定需要已连接并由 HIVE 识别的 MADE90。固件版本列表不声明各模式的 HID 身份，也不能确认本次 WASM 编译对应的设备实际固件。
- [E2E UI 演示规格][e2e] 存在 `alias/family: made90`、`display_name: MADE90` 与接收器规格；其记录性质是虚构配置样例，不能当生产设备身份、实测枚举结果或可用于匹配真实设备的参数。

**尚未证实**：真实 MADE90 的每模式/连接方式 VID/PID、产品字符串、一个设备的接口数量和实际 collection usage、是否另有 Codex Micro 接口、HID 描述符、report ID/长度、蓝牙与接收器的数据差异。没有从公开客户端字面数字反推出身份，也没有尝试让 HIVE 把模拟器认成真实设备。

## 4. A1–A6：可确认配置语义，不能将它写成 runtime 协议

### 4.1 真实配置数据和运行路径

[通用键码表][keycodes] 中 `key_code_default.key` 记录形如：A1–A6 的 `keywords`、`name`、`alias` 是 A1–A6，共同 `type` 为字符串 `5`、`stype` 为字符串 `1`，`code` 依次为 `0x01`…`0x06`。相同文件 `use_old_num` 旧记录中的 A1–A6 全部是 `type/stype=255`、`code=0xff`。这两组实际数据说明配置编号需连同类别和版本解释，**不是 report byte 或 USB Usage**。

[MADE90 专用 Super Dock 模块][dock] 的实际业务代码而非显示字符串进一步支持这一解释：

- `wr`（映射选择处理）针对物理矩阵键，将所选 AI 功能转换为键位配置对象，通过 `set_code_info` 交给设备配置层，选择对应矩阵位置，并在修改后刷新键配置；旋钮的功能配置则走 `set_func_info` 分支。
- `get_func_info`/`load_func_info` 中使用 `ai_multi_btn`、`ai_mode_info`、`multi_btn_func` 等字段读取当前模式与功能列表。
- [设备页][device] 进入时预读同一模式状态；[核心 WASM][core] 可见 `KeyFunc`、`ai_multi_btn`、`ai_mode_info` 和对应读取/配置错误标签，表明并非仅在 UI 本地切换文字。

[官方指南][guide] 的第一层是将物理数字区 1…6 配置为 Agent 1…6，再在 Codex App 设置逻辑键的实际动作。因此以上是**键盘物理键 → Codex 逻辑功能的配置**，未观察到按压 A1 后这些配置对象反向变成某个输入事件的证据。

### 4.2 普通键事件：独立而且已有实际测试依据

[运行时适配模块][legacy] 内 `useKeyEvent` 的 Web 分支启用普通 DOM 事件监听，`Hn`/`Un` 绑定/移除 `keydown`、`keyup`。正常化规则按 `KeyboardEvent.code` 将 `Digit1…6` 转为常规旧 keyCode，数字区用另一组值；随后键盘测试 WASM 加载公开通用配置。它的绑定读取网页 KeyboardEvent 属性，而不是通过 HID 设备选择器识别产品。

[工具 UI 模块][tool] 监听其内部标准化 `dev_event` 与 `keyboard_info`：显示 `name`、`ev_type`、`time`、`delay`、`key_click_count`、`key_code` 及可取得的系统键码/扫描码，区分 `keydown` 与 release。这是实际应用数据流，不是单纯查键表。UI 未要求所选普通键来自 MADE90。

[前篇 §7](made90-signal-research.md#7-后续实际验收2026-12-09) 已通过普通 HIVE Web Tool 实测上排 1…6，并把其 UI 观察值转录为项目自有 fixture。数字区 1…6 的测试仍未完成，不能把显示行的 `Key code` 当成厂商 HID 原始报文。W3C [UI Events code 规范][uievents]、[USB-IF HID Usage Tables][hut] 明确是分别定义的位置名称与标准用途；普通键配置 `code`、DOM keyCode、测试 UI 所显示的 Key code 和设备报告类型是不同命名空间。

[Chrome WebHID 文档][chrome] 明确标准键盘等受保护的 top-level collection 报告不由网页 WebHID 访问。因此「浏览器正常键事件」和「HIVE 厂商配置 WebHID 数据」并不矛盾，也不需要绕过保护或监听无关的键入内容。

### 4.3 是否存在原生 A1–A6 runtime 路径？

本次检查的公开 `mghive_core`、`service_core`、`keyboard_tester` WASM 可打印字符串中，未找到 `codex` / `agent` 名称；核心有 `dev_event` / 普通 `keydown` / `keyup`，但没有从这些字符串识别出 A1–A6 专用运行时解析器。MADE90 专用 UI 中看到的是配置读取/更新和局部 UI `keydown` 监听，没有观察到 A1–A6 按下/释放订阅、按键报告解析、按 Agent ID 更新任务状态的 Web 业务链路。**这不是证明不存在**：二进制可能以数字表、未命名代码、其它模块、设备固件或桌面服务实现；本次不做完整 WASM 反编译或运行验证。

目前最保守的架构解读是 HIVE 负责设定键盘的 Codex 模式映射和跟随选项，Codex App 负责其逻辑动作；运行时可能使用另一路径。此为待验证的工程推断，不能声称 HIVE 绝不会接收原生信号，也不能声称它已经接收。

## 5. 普通灯光控制及 Codex 状态反馈是不同功能

### 5.1 实际 MADE90 灯光配置链路

[MADE90 设备页][device] 的 `dev.tab.keyled` 动态加载 **[KBDevKeyColor-D61rCxAY.js][led]**（注意并非其它型号共用的 `KBDevKeyColor-DelwQq_E.js`）。该模块内的 `jt` 主动读取灯效的基础信息、单效果信息及 `keyswitch_led`；`load_led_info` 处理与当前设备对应的返回数据。可见灯光模型包含键颜色 `keycolors`、键灯开关、灯效模式、分区及范围、键灯 overlay、运动灯效的全局与区域参数。切回页面或窗口重新获得焦点时也有重新读取逻辑。

[机械键盘灯效编辑组件][effects] 与 [MADE90 灯光模块][led] 中，改灯效、范围合并或参数时产生实际的 `set_led_info` 配置请求；之后会刷新状态。参数的业务类别包含速度、亮度、调色板、RGB 颜色数据、透明度、区域几何等。这里给出的仅是语义类别，不是底层可发送的报告格式。核心 WASM 的可见字符串有这些对应读写业务，例如 `get_led_info`、`set_led_info`、`keycolors`、`led_motion_base_info`，及键灯/外框灯配置字段。故可确认 HIVE 确有完整普通灯效配置路径，而不是只能显示静态 RGB 示意图。

**未由此确认**：每个物理 Agent 键均可由外部应用任意实时赋色、一次灯帧的报告格式、RGB 位宽、值范围、更新频率、写入是否持久、设备是否支持标准 LampArray、模式与各传输的兼容性。正常灯效预设编辑与实时状态帧是不同使用场景；不应频繁将用户配置当成实时灯帧重写。

### 5.2 Agent 跟随氛围灯的实际配置

[Super Dock 模块][dock] 的 `Tr` 不只是修改 UI：它从已配置 A1–A6 的可选集合挑出一个键，在增强灯选项改动时通过普通功能配置路径设置 `ai_effect` 对象；读取相应 `load_func_info` 时还原 UI。对象的两个直接观察字段为 `use_outframe_follow_key_led` 与 `outframe_follow_func_id`：前者表达外框灯跟随是否启用，后者表达被跟随的功能标识；只有已有可选 Agent 按键才允许开启。核心 WASM [core] 同样出现这两个字段及 `ai_effect`、`ai_mode` 相关读写错误标签，证实这是设备配置语义。

值得注意的是，观察到的配置对象表达 **是否跟随、跟随哪一键**，没有 `thinking`/`running`/`waiting`/`done` 等输入状态流、给六路分别指定任务状态或任意按键颜色的运行时数据。主模块翻译称氛围灯实时反映被选中 Agent 的运行状态，但这是功能描述；[官方 Codex 指南][guide] 与 [OpenAI × Work Louder 原版 Micro 产品页][micro] 也不能补出 MADE90 的第三方实时控制契约。

据此可以设计独立的本地 `DeckFrame`/模拟器来表达六槽状态与一个被选择的氛围灯目标，但需将其标识为 AgentDeck 自己的抽象。不能把 `ai_effect` 配置对象当成实时灯帧，也不能从其它原版 Micro 硬件照搬协议、设备身份或状态枚举。

## 6. 无硬件验收与官方支持边界

| 候选路径 | 公开证据 | 可进行的验收 |
|---|---|---|
| HIVE 通用键盘工具 | [工具][tool]、[tester WASM][testerwasm]、[官方指南][hive-guide]；前篇有普通网页按键实测。 | 已有同一普通事件顺序转录回放路径；不能当 A1–A6 原生协议验收。 |
| HIVE 普通 Demo | [主模块][main] 普通演示分支加载 [made68pro.json][demo]；适配模块按样例 `KeyValue`/`KeyColor`/`KeyFunc` 产生配置响应。 | UI 示例配置，不证明 MADE90 支持或硬件信号回放。 |
| 厂商 UI E2E | [E2E 演示规格][e2e] 包含型号元数据与配置样例。 | 只说明厂商自己有 UI 测试 fixture；非公开开发 API，不尝试启用内部测试方式。 |
| Apple 自有测试外设 | [Creating virtual devices][apple-virtual] / [Virtual HID Device entitlement][apple-entitlement]。 | 在正常权限下测试标准键盘事件与独立应用通信；不是生产 MADE90 身份。 |
| Work Louder Input | [官方 Cursor 插件][cursor] 支持列出的 Work Louder 硬件与授权流程，但没有 MADE90。 | 向厂商确认支持矩阵；现阶段不能称为 MADE90 的支持接口。 |

建议把项目后续验收分为三个并行的独立结果：

1. 普通按键标准夹具与 AgentDeck 逻辑：已有进展；保持明确来源、重复/断开处理、无真实命令副作用。
2. 本地灯状态抽象与模拟器：可用确定性测试验证六槽状态映射及所选槽跟随，不对硬件发送任何报告。
3. MADE90 原生接入：仍由厂商支持的接口、明确授权的实际只读设备观察或有出处的官方 runtime fixture 阻塞。索要真实设备模式/传输支持矩阵、原生 A1–A6 的按下释放语义、独立状态灯接口（非仅灯效配置）、恢复正常键盘灯效的方法，以及公开支持的无硬件测试方式。没有厂商承诺及可验证信息时保持未验证状态。

## 7. 本次静态快照与原始资料

以下均为官方第一方公开资源。本次下载的主 JS、适配模块、Super Dock、Tool、键码表、Demo 等哈希与前篇记录对应一致。哈希只是快照复核依据，不表示厂商给出的 API 版本或签名。WASM 只读字符串观察并未执行它们。表中资源名与链接可用于复核对应的普通配置语义。

| 资源 | SHA-256 |
|---|---|
| [index-_h9vCq66.js][main] | `8009b795a6c595637afa9539f7ef139258e8b1d076850c64e395a299b5dfd108` |
| [legacy-zH2fXCj7.js][legacy] | `02d98ac0b8c1d76313817291dfb00c34eab10f394081466d94fd1429ddd7bd7a` |
| [OneDevice-CKvcH5PR.js][device] | `cd15c83f1668b38f86f9fa4df12ae2cafe54d1ad05d774872601982d615d37c8` |
| [KBDevKey.version-DZjddXCz.js][version] | `eb24987dbc389a5dc4508b0cd997f97bb573a7bdb89f0048e7b8bcd8c5bd47a5` |
| [KBDevSuperDock-DyOUZ6h2.js][dock] | `2a1c6cd85a02904a5a94db3e92ed0aa247f064244c8f4051d0b04e3c4808a47e` |
| [KBDevKeyColor-D61rCxAY.js][led] | `1c77597c9c58859a2baaae7303b12bc30373889450d0770c72b29ed0bb1aa48c` |
| [MechanicalKeyLEDEffectConfig-TcNjruWm.js][effects] | `c2d337bd0b0d6cf0f05b9d953531149d5cb569264d676aee52bb062750902dc1` |
| [Tool-Ac1QkYCk.js][tool] | `5ef07d48fd9c896fcf5e12a1de06b0691ce32dde5ffe68a58563c444f9652d9e` |
| [kb_keycode.json][keycodes] | `495597064c7c82205a1c760a9789017d846ab6a2a262b13b35751ac9a15d2078` |
| [kb_common.json][common] | `69f50ed3c565625bb79041682e4c32f04aba9ac4c7ddbadea9a10d0ef23169d9` |
| [mghive_core_bg-SAz1t3fm.wasm][core]（1,726,322 bytes） | `d7b8bcfe1ac217cb945d45e8deb0c7388be00dbf1e78be57634b2066a57af0d7` |
| [service_core_bg-ClnCuuoO.wasm][service]（525,103 bytes） | `7001b4590fd940061f9b1b0e5414bcf2030f6f95cb8de15ec7650c0bb6ee85d9` |
| [keyboard_tester_bg-BsJDi8Z0.wasm][testerwasm]（243,210 bytes） | `cfc515592d98288ba90437f9134a819a8bb50a283376cf0d8e77898cc6491c89` |
| [E2E 演示规格][e2e] | `796d325134bf508e54f3ed3e91eca06ac99d7c904092cc0996d57b04065c759f` |
| [普通 Demo][demo] | `f71a8690b899e8a80691a5a15d9c3de056f1cf649c6aa2a2ed7622b4ecde85a6` |

[web]: https://hive.melgeek.com/
[main]: https://hive.melgeek.com/assets/index-_h9vCq66.js
[legacy]: https://hive.melgeek.com/assets/legacy-zH2fXCj7.js
[device]: https://hive.melgeek.com/assets/OneDevice-CKvcH5PR.js
[version]: https://hive.melgeek.com/assets/KBDevKey.version-DZjddXCz.js
[dock]: https://hive.melgeek.com/assets/KBDevSuperDock-DyOUZ6h2.js
[led]: https://hive.melgeek.com/assets/KBDevKeyColor-D61rCxAY.js
[effects]: https://hive.melgeek.com/assets/MechanicalKeyLEDEffectConfig-TcNjruWm.js
[tool]: https://hive.melgeek.com/assets/Tool-Ac1QkYCk.js
[keycodes]: https://hive.melgeek.com/default/devices/kb_keycode.json
[common]: https://hive.melgeek.com/default/devices/kb_common.json
[core]: https://hive.melgeek.com/assets/mghive_core_bg-SAz1t3fm.wasm
[service]: https://hive.melgeek.com/assets/service_core_bg-ClnCuuoO.wasm
[testerwasm]: https://hive.melgeek.com/assets/keyboard_tester_bg-BsJDi8Z0.wasm
[e2e]: https://hive.melgeek.com/assets/e2eDemoDeviceSpecs-V-2T09oy.js
[demo]: https://hive.melgeek.com/default/example/made68pro.json
[product]: https://download.melgeek.cn/zh/p/made90/
[guide]: https://codexguide.melgeek.cn/
[hive-guide]: https://www.melgeek.com/pages/hive-driver-guide
[chrome]: https://developer.chrome.com/docs/capabilities/hid
[hut]: https://www.usb.org/document-library/hid-usage-tables-17
[uievents]: https://www.w3.org/TR/uievents-code/
[micro]: https://openai.com/supply/co-lab/work-louder/
[cursor]: https://github.com/worklouder/cursor-plugin
[apple-virtual]: https://developer.apple.com/documentation/CoreHID/CreatingVirtualDevices
[apple-entitlement]: https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.hid.virtual.device
