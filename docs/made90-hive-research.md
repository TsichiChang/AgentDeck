# MADE90 / HIVE 与 AgentDeck 的 macOS 集成可行性调查

调查日期：2026-12-09。范围：购买前，AgentDeck 能否**自行识别实际 MADE90、接收六个 Agent 键输入、驱动其实体状态灯**，而非只用厂商 HIVE + Codex App。没有实物，未安装、运行厂商客户端，未刷固件。下文区分官方说明、公开客户端实现观察、工程推断及未验证事项。

## 1. 购买结论

**如果目的是获得一个能立即使用的 T3 六键 + 实体实时 RGB 控制台，暂缓购买；如果它本身就是想买的键盘，或者愿意买一台用于硬件验证，则有较强理由进行有退换保障的单机试验。**

MADE90 的六个 Agent 键并非传闻：MelGeek 官方 [Codex 模式使用指南（含出厂键位图）][guide] 明确标出数字区 1–6 对应 Agent 1–6，并有 HIVE 配置、Codex 模式切换的正式流程。HIVE 的公开网页实现还引用 A1–A6、按所选 Agent 跟随状态的氛围灯、WebHID 设备选择和 MADE90 专用匹配逻辑（[网页入口][web]、[公开主 JS][mainjs]、[Super Dock UI][dockjs]）。这些是强有力的**硬件平台可行性线索**，不是 AgentDeck 兼容性保证。

| 能力 | 购买前结论 | 证据及边界 |
|---|---|---|
| macOS 官方驱动 | 已确认 | [下载中心][download] 明确当前 macOS 客户端仅支持 MADE90；当前页面的数据只有 Apple 芯片下载项，Intel 为 `null`，不能把旧版 Intel 下载误当成当前支持。 |
| 识别实际键盘/插拔 | 高可行性，未实测 | [Apple IOKit][manager] 支持 HID 枚举，HIVE 网页有 WebHID 选择及 MADE90 匹配逻辑。真实 VID/PID/各模式接口尚未知。 |
| 六键作为标准快捷键控制 AgentDeck | 有条件可行 | AgentDeck 已有六槽全局快捷键；需要确认 MADE90 标准模式的六键能否分别重映射为不冲突的普通键/组合键，并在 HIVE 关闭后工作。 |
| 原生 Codex 模式六键输入 | 逻辑功能已确认；第三方访问未确认 | 官方指南的 A1–A6 是 Codex Micro 模拟键位，不保证它们产生常规 macOS 键盘事件，也不保证第三方能解码。 |
| 实时状态 RGB / 氛围灯 | Codex 原厂路径已确认；AgentDeck 路径未确认 | [MelGeek 官方发布][announce]、[公开 UI][mainjs]；尚无 MADE90 对外灯光协议、支持的 SDK 或已验证第三方写灯能力。 |
| 不依赖 HIVE/Codex 运行 | 未确认 | 官方指南的配置步骤要求 HIVE 桌面端和 Codex App；不说明配置持久性、运行时依赖及多个客户端并发。 |

**Go / No-Go 标准：** 标准模式六槽快捷键可工作但 RGB 不可写，只能交付「实体输入 + 虚拟灯」，不能宣称完整集成；原生六键独立可识别、六个槽灯可独立更新、选中槽氛围灯可更新、退出恢复正常键盘且不依赖 Codex App，才满足完整目标。若厂商能书面提供正式支持的 SDK 或 HID 报告规范，且允许第三方本机应用使用，购买风险明显下降。

## 2. MADE90 官方能力证据

### 2.1 产品与当前客户端

- MelGeek 蜜氪经认证的官方微博 2026-12-01 发售公告（[新浪转载的原账号内容][announce]）称「MADE90三模机械键盘」并明确说「Codex自定义深度映射，常用指令一键调用，RGB灯光实时反馈任务状态，进度一目了然。」2026-12-03 [同一官方账号演示][demo]称数字键盘可映射 Codex Micro，将任务创建、请求确认、语音输入等绑定至实体按键。这里采信品牌自己的功能描述，不采信转载媒体推测的协议或规格。
- [中国官网下载中心][download] 2026-12-09 读取原始 HTML，正文为「目前仅支持 Made 90；其他设备系列支持正在努力开发中…」，Windows 为 Win10 及以上 64 位，网页端支持 Chrome、Edge。页面内公开 JSON-LD 标注软件版本 `Hive 2.1.10`，公开下载选择器数据 `macDownloads.apple` 有下载 ID 而 `macDownloads.intel` 为 `null`。Apple 芯片版的普通公开下载入口对应 [此链接][macdownload]（页面选择器 [JS][downloadjs] 与 HTML 数据所示）；未下载 DMG、未验证实际客户端版本、签名或最低 macOS 版本。旧版 Hive 1.0 的 Apple/Intel 下载和系统要求不适用于当前 MADE90 客户端。
- [MADE90 官方支持页][product] 列 `MADE90_Firmware_V1.0.6`，日期 2026/11/27；[下载中心][download] 也列 `MADE_DONGLE_Firmware_V1.0.6` 同日。固件存在不等于有开放接口。官方 [说明书入口][manual] 的 HTML 指向 [2026-11-27 PDF][manualpdf]，PDF 直接普通下载返回 HTTP 403，未尝试规避，因此不引用未读到的规格，也不将第三方镜像视为已验证原件。

### 2.2 六键是真实逻辑键，不是额外独立的六个物理键

最直接证据是厂商官方 [Codex 模式使用指南][guide]，包括可视化演示和「出厂默认键位」图。直接读取其 HTML（而非只依赖搜索摘要），以及内嵌出厂默认键位图片（alt：`MADE90 出厂默认键位图`）核实：

1. 开始前已安装 HIVE 桌面端和 Codex App，连接 MADE90 且 HIVE 识别。
2. MADE90 → 超控岛 → Codex 模式；选中数字区按键/旋钮，映射对应 Codex Micro 键位，也可沿用出厂映射。
3. Codex App → 设置 → Codex Micro，配置对应逻辑键的实际操作。

出厂映射图（Codex 模式，**自定义后以 HIVE 显示为准**）：

| 物理件 | 默认逻辑功能 |
|---|---|
| 数字区 1、2、3、4、5、6 | Agent 1、2、3、4、5、6 |
| ×、− | Yes（批准）、No（拒绝） |
| ÷、8、7、9 | 模拟摇杆 上、下、左、右 |
| 0、. | 语音键、切换快速模式 |
| +、Enter | 创建分支、Enter |
| 右旋钮 | 默认 Micro 旋钮；两旋钮均可映射为 Micro 旋钮 |
| 上方 Button A/B、NumLock | 锁定，不支持映射为 Codex Micro 键；长按 Fn+NumLock 循环切换标准/Codex 模式 |

因此不要把「超控岛 A/B」和「Agent A1–A6」混为一谈。数字区在 Codex 模式承担特殊功能，标准数字输入与 Agent 输入能否在第三方同时使用，必须实测。官方流程分 HIVE 的物理键→Micro 逻辑功能与 Codex App 的逻辑功能→动作两层，这解释了为什么只把键盘绑定进 HIVE 并不等于能控制 T3。

### 2.3 RGB 的两种层次

- 官方发布确认 Codex 工作流 RGB 实时反馈（[原厂公告][announce]）。[官方指南键位图][guide]展示数字区不同颜色，但图片不是可编程逐键灯协议。
- [公开 HIVE 主 JS][mainjs] 的英文 UI 字符串明确 `Enhanced status indicator` / `When enabled, the keyboard's ambient light reflects the running state of the selected agent in real time (thinking / generating / done)`；`Select AI Key`；若没有 Agent 映射提示 `Set an A1-A6 function on a numpad key first`。这证实额外氛围灯针对**选中的一个 Agent**跟随，不是承诺六个氛围灯区独立工作。[Super Dock UI][dockjs] 也出现绑定选择。原厂状态的具体颜色/动画、刷新速率、设备能否任意显示六路 T3 状态均未验证。
- [OpenAI 与 Work Louder 的官方 Codex Micro 产品页][micro] 明确原版 Micro 设备的 Agent Keys 实时 RGB 对应 thinking/running/waiting/done（另有 Idle），提供切换会话前状态信息。MADE90 官方使用的是「映射为 Codex Micro」，这使相近的逐键状态功能值得验证，但不能把原版硬件的 VID/PID、报告格式、支持的颜色、状态枚举或 SDK 直接移植到 MADE90。

MelGeek [HIVE 驱动指南][hiveguide]、[FAQ][faq]、[HIVE 产品介绍][hiveblog]也记载键位映射、Fn 组合、宏、配置档、灯效；指南的机械键盘示例主要为 O2，磁轴示例主要为 MADE 系列/Real67。MADE90 是较新三模机械键盘，不能据此断言它能把任意数字键映射为 F13–F24、配置一定存储在板载或支持动态逐键色彩写入。

## 3. 真实设备与编程接口：已有线索、尚无契约

### 3.1 MelGeek 公开客户端静态观察（2026-12-09 快照）

通过 HTTPS 正常 GET [官方 HIVE 网页][web] 及其 HTML/公开模块引用，隔离目录保存为文本并静态阅读，没有执行 JS、登录、访问非公开接口、请求设备或运行厂商二进制。对被禁止下载的说明书内容不作绕过。以下内容可从对应公开客户端资源复查；版本化文件可能在后续发布中变动。

| 官方公开客户端资源 | 实际观察 | 如何解读 |
|---|---|---|
| [网页 HTML][web] | 页面自述 `Instantly edit your MelGeek keyboard profiles and colors from the browser.`；Safari 不支持，建议 Chrome/Edge 或 macOS 客户端。 | 网页配置存在，不等同对第三方开放。 |
| [主 JS][mainjs] | 普通 UI 连接路径使用 `navigator.hid.requestDevice` / `navigator.hid.getDevices`，匹配辅助函数在该分支检查 `vendorId` 为 1046 或 14420（十六进制 0x0416 / 0x3854），名称正则 `made\s*90`，或已知 MADE90 设备记录的 `pid` / `sub_pid` 是否等于 `productId`。 | **仅为内部候选筛选条件**，未获得实际 MADE90 PID，不构成 VID 所有权证明，也不能将所有这两个 VID 的设备当作 MADE90。网页还含其他型号的筛选和 Bluetooth 入口，不能推导 MADE90 三种传输都可写灯。 |
| [设备识别/版本 UI 模块][versionjs] | MADE90 专用别名集合 `made90`、`made_dongle`，接收器/子设备记录存在。 | 需要考虑 2.4G 接收器与真实键盘的双层关系、模式变更及重连；这些 alias 是厂商 UI 元数据，不一定是 macOS HID Product 字符串。 |
| [MADE90 页面模块][devicejs]、[模式切换 UI][modejs] | 专用设备设置页、Standard/Codex 模式切换及重连状态。 | 模式切换有重新识别设备的可能；不要假设 ID、句柄、接口一直不变。 |
| [Super Dock UI][dockjs]、[主 JS][mainjs] | UI 确有 A1–A6、C1–C7、旋钮/摇杆逻辑控件；引导 `Simulated as Codex Micro. Go to … Codex … settings to configure key functions.` 并链接 [厂商 Codex 指南][guide]；状态增强灯的选择控件存在。 | 映射数量及功能可以确认；UI 标签并非 USB Usage、report ID、包布局或对外 SDK。 |

[Chrome WebHID 官方说明][chrome]明确普通键盘/鼠标集合属于受保护用途，即使用户同意设备选择也不能访问其受保护报告；WebHID 可访问其他未受保护集合。这意味着 HIVE 能通过浏览器配置键盘**提示存在可供设备配置的 HID 接口**，不是证明它可通过 WebHID 读取普通键盘键值。macOS 原生访问与 WebHID 的权限模型不同，但都需尊重系统限制。

**截至调查日没有找到 MelGeek 公开承诺支持第三方开发者的 MADE90/HIVE SDK、文档化 HID 报告规范、外部本地 IPC、灯光 API、插件注册机制或 T3 集成说明。** 检索范围包括官方指南、FAQ、下载中心、支持页、国内外官方站点关键词（MADE90 / Codex / HID / SDK / API）以及上述公开 UI 资源；不是厂商确认这些接口不存在。内嵌 UI 代码是当前应用的实现，不是一个稳定 API 的许可或兼容性承诺。没有根据推测填入实际 PID/usage/report ID、包长度、协议字节、键码或灯光命令。

### 3.2 Codex Micro/Work Louder 生态：有第三方集成先例，不能当 MADE90 API

[Work Louder 官方 Cursor 插件仓库][cursor] 是有价值的公开集成先例：通过运行中的 Work Louder Input、用户配对/授权、`@worklouder/input-kit` 赋予六个硬件键会话切换及状态灯等能力。其 README 的支持设备为**Work Louder Codex Micro、Creator Micro v2（Base/Pro）**，不列 MADE90。OpenAI [原版 Codex Micro 产品页][micro] 也指定 Codex 与 Work Louder Input 软件；没有声明 MelGeek 属于该 SDK 支持范围。可以向双方确认 MADE90 是否能作为受支持设备使用该路径，未确认之前不安装、不冒充原版设备、不把别人的设备标识硬编码在 AgentDeck 中。社区存在其他 Micro 实现，不是官方 MADE90 契约，本调查不使用其推测报文。

### 3.3 macOS 应用的标准 HID 能力及边界

Apple 提供普通用户态 IOKit HID API，不必先写内核驱动或 HIDDriverKit 扩展：[IOHIDManager.h][manager]、[IOHIDDevice.h（user space）][device]、[Apple 公开 HID 头文件仓库][applehid]。AgentDeck 最低要求 macOS 14（仓库 `Info.plist`、`README.md`），优先用 IOKit 维持兼容；如使用现代 Swift [CoreHID][corehid]，须按 Apple SDK availability 检查并做兼容回退。

| 目标 | 原生能力 | MADE90 仍需验证 |
|---|---|---|
| 枚举/身份 | `IOHIDManagerCopyDevices`、匹配/移除回调；`IOHIDDeviceGetProperty` 查 VendorID、ProductID、Product、Transport、PrimaryUsagePage/Usage、SerialNumber（若提供）、LocationID 等。 | 实际各接口属性，标准/Codex 模式与 USB/2.4G/BT 的区别。同款多设备要用可用的序列号/位置或用户绑定；不能只匹配字符串。 |
| 描述符/输入 | 可查看 `kIOHIDReportDescriptorKey`（若提供）、`IOHIDDeviceCopyMatchingElements`；授权后可注册输入值或报告回调。 | 是否有独立 Agent 逻辑事件、标准键或厂商用途、系统是否允许读取、按下/释放/长按行为。 |
| 写状态灯 | `IOHIDDeviceSetReport` 可发送规定格式的 Output/Feature report，`IOHIDDeviceGetReport` 可读取支持的报告。 | 明确受支持接口及报文含义、每槽独立 RGB 或仅氛围灯、是否要保持会话连接、HIVE/Codex 的竞争写入和错误语义。传输 API 能用不等于协议已知。 |

[USB-IF HID 规范][usb]与 [HID Usage Tables 1.7][hut] 定义键盘、LED、厂商定义用途及报告结构；标准键盘页的 F13–F24 可作不常用快捷键候选（参见 [HUT 1.3 键盘表][hutfkeys]），**不是已经确认的 MADE90 映射能力**。常规 Num/Caps/Scroll Lock LED 不能证明有通用的逐键 RGB；描述符只证明设备声明了什么字段/报告，不保证揭示所有厂商用途语义。严禁向未知用途、未知长度、未知 report ID 盲写或向固件/升级接口尝试命令。

权限方面，Apple [输入监控说明][permissions] 指出后台键盘活动观察由用户在「系统设置 → 隐私与安全性 → 输入监控」授权。Apple DTS [相关说明][dts] 也确认常规键鼠监听受此约束。原生代码可使用 `IOHIDCheckAccess` / `IOHIDRequestAccess` 检查/请求 ListenEvent。若沙盒化，另检查 [USB 设备 entitlement][usbentitlement] 及实际返回值。枚举不等于有输入/写权限；拒绝时保持虚拟 Deck 和快捷键路径，不要求 root、不关闭系统保护，不全局收集或记录普通按键内容。非独占打开，除非有明确必要与用户同意，不 seize 主键盘。

## 4. AgentDeck 落地步骤与验收

当前项目已实现设备无关 `DeckInput` / `DeckFrame`（`Sources/Models.swift`）、六槽稳定映射（`Sources/SessionBoard.swift`）、状态轮询与过期处理（`Sources/SessionSynchronizer.swift`）、用户确认闸门（`Sources/CommandGate.swift`）和 T3 CLI adapter（`Sources/T3Client.swift`）。`README.md` 记录全局 `Ctrl+Option+Command+1…6` 选择槽位，`Q/W/E/R/T/Y/U` 准备命令，虚拟 RGB 等。硬件应只是输入/输出 adapter，不是第二套会话状态机。

| 里程碑 | 验收（无设备前 / 到手后） |
|---|---|
| M0：设备无关功能 | 先用虚拟输入和模拟灯帧测试：六槽稳定映射、翻页、过滤、过期/断连状态、确认只执行一次；输入输出 adapter 可关闭，不妨碍常规 app 使用。无实物即可测。 |
| M1：只读真实设备识别 | 到手先 USB；关闭 HIVE/Codex，记录标准模式可见接口的 VendorID/ProductID、Product、Transport、UsagePage/Usage、报告长度（若有），手动切换 Codex 模式重做；再验证 2.4G 与蓝牙。拔插、睡眠唤醒、一台其他键盘和两台同款的区分；不要仅按候选 VID 自动连接。不记录序列号到公共日志，不读取普通键入内容。 |
| M2：低风险快捷键桥 | 通过官方 HIVE UI 在标准模式尝试将六个指定键绑定现有全局组合键（或有明确映射能力时选 F13–F18）；关闭 HIVE 并重连测试是否持久。测试应用不在前台时、输入法、键盘重复、与其他工具冲突；注意该现有方案不区分设备来源。通过可先交付实体输入 + 虚拟灯。 |
| M3：原生 Agent 键接入 | 在官方模式下正常操作，用受支持的接口或普通、用户授权的只读 HID 诊断辨别六个逻辑按键；先只按 A1–A6，不采集其他用户键入。每个逻辑键映射到当前稳定槽位，按键一次只选择一次；松开、长按、重复、掉线不误触，其他键和标准模式保持正常。没有厂商规范或无法安全区分报告时不进一步启用原生控制。 |
| M4：经支持的 RGB 接口验证 | 优先使用厂商正式 API 或文档化报告；明确每个槽位/氛围灯的控制范围、清除/恢复命令和版本。在实物上单槽变色、六槽不同色、选中槽氛围灯、断开重连恢复；用去重、限速的状态帧写入，不盲写、不更新固件、不与原厂程序竞争控制。条件不足则停在 M2/M3，明确显示「实体灯不支持」。 |
| M5：联调 T3 与错误路径 | 只有 M3/M4 各自通过才开启相应功能。全链路验证 T3 待处理、运行、空闲、过期、断开和分页，不把未知状态映射成成功；观察空闲 CPU、延迟、睡眠重连、系统权限撤销、HIVE 开/关的影响。macOS 14 起不同系统版本及各连接方式分别登记支持矩阵。 |

T3 动作边界：仓库 README 说明当前只验证 `thread list/show/start/send`，无公开 CLI 直接处理权限批准/拒绝、中断运行、重新配置模型等命令。**不要让 MADE90 的 Yes/No 等键自动批准 T3 请求。** 若未来要扩展命令键，接 `CommandGate` 的准备和明确确认流程，无法支持的动作保留在 T3 原会话中处理。即使 Codex 有批准/拒绝、语音和旋钮功能，也不必在 AgentDeck 第一版复制。灯的颜色由我们本地可靠状态映射决定，不能把厂商的 Codex 状态枚举当成 T3 真值；不可读状态用未知/过期显示，不误报完成。

## 5. 采购前向 MelGeek 核实的具体问题

可使用 [官方支持页][support] 的 service@melgeek.com 或购买渠道客服。建议发送技术问题（以下仅拟稿，未实际联系厂商）：

1. macOS 当前 HIVE 2.x / MADE90 固件版本下，USB、2.4G、Bluetooth 各自是否支持 Codex 模式与状态反馈？当前 Apple 芯片客户端的最低系统版本？Intel 客户端计划？
2. 有没有允许第三方本地 app 使用的 SDK、插件、IPC/API、标准 HID LampArray 或厂商扩展 HID 文档？请提供公开下载/文档、许可证、版本兼容性和支持联系人。
3. 请提供标准/Codex 模式、各传输方式的真实 VID/PID、HID usage page/usage/报告规范，以及哪一个接口为 Agent 键/灯光；是否支持识别同款多个设备？
4. 数字区 1–6 能否按普通组合键或 F13–F18 分别重映射？是否写入板载，拔插、断电和关闭 HIVE 之后是否保持？A1–A6 输入是否可以在不运行 Codex App 的情况下由普通 macOS 应用合法读取？
5. 是否支持六键独立动态 RGB、选中 Agent 氛围灯，由第三方提供状态而非只能由 Codex 驱动？色值/状态范围、更新频率、恢复/退出操作及并发约束是什么？MADE90 是否受 Work Louder Input / input-kit 官方支持？
6. 能否提供 macOS 测试设备或正常退换验证条件？确认无法使用第三方实体状态灯时是否仍可退货。

如果只得到「支持 Codex」或「HIVE 可以改键/灯光」，没有明确回答第三方输入与输出接口，仍按未验证处理。

## 资料索引

均为 2026-12-09 查阅的资料；公开 JS 只作为当时实际发布的客户端行为证据，不代表稳定文档。官方微博内容以新浪承载的认证品牌帖文为来源；并未使用转载媒体、第三方 HID 逆向文章或论坛用户报告作为 MADE90 技术事实。

[guide]: https://codexguide.melgeek.cn/ "MelGeek Hive Codex 模式使用指南（含出厂默认键位图）"
[download]: https://download.melgeek.cn/zh/ "MelGeek Hive 固件与软件下载中心（原始 HTML、公开 JSON-LD/页面数据）"
[downloadjs]: https://download.melgeek.cn/assets/js/index.B_Xwo4gz.js "下载中心公开页面 UI JS"
[macdownload]: https://download.melgeek.cn/d/0e101576-c6b6-49b0-817f-4067e7f28100 "当前下载页面 Apple 芯片版链接，未实际下载"
[product]: https://download.melgeek.cn/zh/p/made90/ "MADE90 官方支持/固件页"
[manual]: https://download.melgeek.cn/user-manual/made90 "官方说明书入口"
[manualpdf]: https://pancdn.melgeek.cn/user-manual/MADE90_%E9%94%AE%E7%9B%98_%E8%AF%B4%E6%98%8E%E4%B9%A6_%E7%BA%BF%E4%B8%8A%E7%89%88_261127.pdf "官网说明书 PDF 链接（本次返回 403，未阅读）"
[announce]: https://www.sina.cn/news/detail/5371277423676321.html "MelGeek 蜜氪官方微博 2026-12-01 发售公告（新浪承载）"
[demo]: https://www.sina.cn/news/detail/5372096538479086.html "MelGeek 蜜氪官方微博 2026-12-03 演示（新浪承载）"
[web]: https://hive.melgeek.com/ "MelGeek Hive Web 官方入口"
[mainjs]: https://hive.melgeek.com/assets/index-_h9vCq66.js "HIVE Web 公开主模块；设备选择、翻译、MADE90 页面加载"
[versionjs]: https://hive.melgeek.com/assets/KBDevKey.version-DZjddXCz.js "HIVE Web 公开设备版本 UI 模块"
[devicejs]: https://hive.melgeek.com/assets/OneDevice-CKvcH5PR.js "HIVE Web 公开 MADE90 页面模块"
[dockjs]: https://hive.melgeek.com/assets/KBDevSuperDock-DyOUZ6h2.js "HIVE Web 公开 MADE90 Super Dock 键位配置 UI"
[modejs]: https://hive.melgeek.com/assets/made90ModeTransition-DiSg9YbR.js "HIVE Web 公开模式切换 UI 模块"
[hiveguide]: https://www.melgeek.com/pages/hive-driver-guide "MelGeek HIVE Driver Guide"
[faq]: https://www.melgeek.com/pages/faq "MelGeek FAQ"
[hiveblog]: https://www.melgeek.com/blogs/melgeek-lab/melgeek-hive "MelGeek Hive 产品介绍"
[support]: https://www.melgeek.com/pages/support "MelGeek 官方支持联系方式"
[micro]: https://openai.com/supply/co-lab/work-louder/ "OpenAI × Work Louder 原版 Codex Micro 产品页"
[cursor]: https://github.com/worklouder/cursor-plugin "Work Louder 官方 Cursor 插件（实际第三方集成示例，非 MADE90 支持证明）"
[chrome]: https://developer.chrome.com/docs/capabilities/hid "Chrome for Developers: Connect to uncommon HID devices，Security and privacy"
[manager]: https://developer.apple.com/documentation/iokit/iohidmanager_h "Apple IOHIDManager.h"
[device]: https://developer.apple.com/documentation/iokit/iohiddevice_h_user-space "Apple IOHIDDevice.h 用户态接口"
[applehid]: https://github.com/apple-oss-distributions/IOHIDFamily "Apple 发布的 IOHIDFamily 源代码"
[corehid]: https://developer.apple.com/documentation/corehid "Apple Core HID"
[permissions]: https://support.apple.com/guide/mac-help/control-access-to-input-monitoring-on-mac-mchl4cedafb6/mac "Apple macOS 输入监控权限指南"
[dts]: https://developer.apple.com/forums/thread/804793 "Apple DTS 关于用户态 HID API / 输入监控权限的回复"
[usbentitlement]: https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.device.usb "Apple USB Device Entitlement"
[usb]: https://usb.org/hid "USB-IF HID 规范及工具"
[hut]: https://www.usb.org/document-library/hid-usage-tables-17 "USB-IF HID Usage Tables 1.7"
[hutfkeys]: https://www.usb.org/sites/default/files/hut1_3_0.pdf#page=92 "USB-IF HID Usage Tables 1.3，Keyboard/Keypad Page"
