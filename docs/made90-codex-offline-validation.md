# MADE90 Codex 报告级离线适配与验收（历史存档）

> [!IMPORTANT]
> **历史研究存档（已被 ADR 取代）**：本文档记录 2026-12-09 早期对 MADE90 Codex 模式（`0xFF00/0x01`、`v.oai.thstatus` 6 槽模型与 `--replay-codex-reports`）的离线协议验证。当前生产架构已彻底移除 `0xFF00` Codex HID 通道与回放入口，统一采用键盘**普通模式**下的 `0xFF60/0x61` Raw HID 灯控（[`swift-melgeek-made90`](https://github.com/TsichiChang/swift-melgeek-made90) / `Made90Lighting`）、内置 `agent-monitor` 四端 Harness 规范六态流与 `0…N` 空间锚点（**Anchor**）。现行架构决策请以 [`adr/0001-drop-codex-hid-for-raw-lighting-and-global-hotkeys.md`](adr/0001-drop-codex-hid-for-raw-lighting-and-global-hotkeys.md)、[`adr/0002-delegate-observation-to-agent-monitor-and-route-by-host.md`](adr/0002-delegate-observation-to-agent-monitor-and-route-by-host.md)、[`adr/0003-extract-made90-raw-lighting-as-standalone-package.md`](adr/0003-extract-made90-raw-lighting-as-standalone-package.md)、[`adr/0004-replace-six-slot-paging-with-attention-queue-anchors-and-layered-surfaces.md`](adr/0004-replace-six-slot-paging-with-attention-queue-anchors-and-layered-surfaces.md) 及最新 [`made90-hardware-setup.md`](made90-hardware-setup.md) 为准。

2026-12-09。以 [官方固件 Codex 接口证据](made90-firmware-codex.md) 和 [原版 Micro 实测接口](https://github.com/eliBenven/freemicro/blob/64258eb6cc3312a43f9f9f86d87e55e0b609ccc5/docs/PROTOCOL.md) 为契约来源。目标是在没有实体 MADE90 的情况下，将模拟推进至完整的双向报告边界，而不把模拟当成官方 HIVE 或实体设备验收。

## 模块与数据流

```text
本地 synthetic HID 报告（不注册系统设备）
  → Made90CodexWire：报告 ID、长度、布局、分包、CRLF 重组
  → Made90CodexEvent：AG00…AG05、press/release、显式 ACT 绑定
  → Made90CodexAdapter：连接、按键去重、断开清理
  → DeckInput → DeckStore → T3Serving
  → DeckFrame → v.oai.thstatus → 分包
  → Made90CodexLocalDisplay：独立的本地报告/六槽验证器
```

`Made90CodexWire` 是纯值类型。只处理 Report ID 6，支持 bare 63 字节及 prefixed 64 字节两种参考布局；显式传递布局，不依靠猜测。限制单条消息长度 4096 字节，拒绝错误长度/标志/前缀并清除残留，忽略其他报告 ID。支持跨报告的 CRLF、多条消息合并以及重连清空。

`Made90CodexAdapter` 不持有任何真实 HID 句柄，使用现有逻辑输入去重。六个 Agent 键默认接入；ACT06…ACT12 只有存在明确的本地一对一命令绑定才准备普通草稿，默认未绑定；没有 Yes/No 自动批准、确认或直接发送行为。旋钮和 `v.oai.rad` 不猜测语义。

输出以六槽的 `v.oai.thstatus` notification 为主，生成原版实测的 `id/c/b/e/s` 字段，不含请求 ID。首次接入与重连完整输出六槽；已生成的相同状态不重复输出。该去重是针对模拟报告生成的，不代表实际传输已应答。六键状态变化与缓存过期由 `DeckFrame` 驱动。当前未将 `sk/sa` 跟随字段加入报文，不假设 MADE90 的实际灯光优先级或 `lights.preview` 对其他键的影响。独立的 201 灯氛围灯 Raw HID 输出编码可在原有回放中验证，不能将两通道静态兼容当成实际共存验证。

`Made90CodexLocalDisplay` 独立按报告长度、前缀、填充和 CRLF 收集输出，再解析完整的六槽状态消息，校验字段、ID 和颜色。它是项目自有 mock，不发送实物 ACK，不模拟品牌设备身份或 HIVE/Codex 内部接口。

## 运行

```sh
./test.sh
./build.sh
./dist/AgentDeck.app/Contents/MacOS/AgentDeck --replay-codex-reports Tests/Fixtures/made90-codex-wire-synthetic-v1.json --project /path/to/project
```

场景包含 30 个事件。JSON 中的 `bytes` 是 Base64 报告数据，独立由 Python 标准库生成而非生产 Swift 编码器生成。`kind` 可为 connect（指定参考布局）、disconnect、report（指定 reportID 与数据）、refresh。整个结构先校验；无 command/confirm 事件。无论报告内容如何，CLI 回放使用 `ReplayReadOnlyT3`，不会执行写入。输出记录 acceptedInputs、selectedSlot、connected、partialMessage、rejectedReport、outputReports、displayedColors、displayUpdates。`synthetic:true, hardwareVerified:false, hiveVerified:false, readOnly:true` 明确声明测试性质。

## 已实测结果

- 两种参考布局、完整消息/分包、大消息上限、CRLF 跨包、多消息聚合、错误报告清理和超长消息恢复。
- 原始夹具由独立的输入字节生成逻辑构造，按压/释放、重复按压、错误 report、其他报告 ID、分包、断开中途消息及重连均通过。逻辑接受序列：A1 A2 A3 A4 A5 A6 A1 A1 A6；一个畸形报告被拒绝。
- 模拟 T3 六条混合 `claudeAgent`/`pi` provider 会话。六槽状态变化经真实生产 `DeckStore` 到原生输出，mock 接收端确认六路颜色；接入、重连、刷新分别产生一次全帧；无状态变化不输出新帧；T3 读失败将全部颜色变为 unknown。
- 显式 ACT07→C1 绑定只生成普通草稿，重复按下不重复准备，切换槽位不能改变草稿目标。模拟后端写入次数为零。默认 ACT07 与 AG06 被忽略。
- 真实 T3 只读回放：30 步、九次有效 Agent 输入、一个错误报告、1 条真实会话、无读取错误；接入和重连各输出 5 个原生状态报告。因真实项目只有一条会话，不能声称六个实际会话已切换，或实际 Claude/Pi 都已被控制。
- 完整 `./test.sh`、`./build.sh`、`git diff --check` 均通过。

## 明确剩余验收

此版本完成的是可测的无设备协议适配，包括报告流与状态反馈模拟。尚缺实际 MADE90 设备身份/模式发现、macOS HID 回调及写入时真实参考布局、原生事件 `act` 语义的真机确认、真实灯光效果、与 HIVE/Codex 并存策略。没有实物和受支持的厂商虚拟设备时，不向 HIVE 注入或伪造设备身份。独立 Claude Code/Pi 状态入口已经另行实测，但本场景通过 T3 的 provider-independent 后端模拟两者，并未实现独立终端后端的命令发送。详见 [运行时路径](agent-runtime-integration.md)。
