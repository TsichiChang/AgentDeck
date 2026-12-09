# MADE90 官方固件中的 Codex 原生运行时接口

2026-12-09。用户建议使用浏览器从中文官网下载，已成功取得两份官方文件。此报告更新此前下载 403 和缺少直接 MADE90 固件证据的结论。只做文件签名、归档、明文字符串和 HID 描述符的静态检查；未安装客户端、刷写固件、执行其中的程序或模拟厂商设备身份。

## 官方原始文件

| 文件 | 大小 | SHA-256 |
|---|---:|---|
| [MADE90 V1.0.6 ZIP](https://download.melgeek.cn/d/28e18e17-a7f0-4901-b97f-6bdf275ade0d) | 394884 | `aeb15f3e0e3d204c84c4c1a89eedc9a330107b8b42bb321b90ed279393b1d187` |
| ZIP 内 `DRIVER_MADE90_FW_1.0.6_HW_1.0.1_20261027195245.mg` | 570832 | `897c96c76c7be53e2297286e8e9a2d1abc768919525fca854c41065502359e89` |
| [HIVE macOS 2.1.12 pkg](https://download.melgeek.cn/d/0e101576-c6b6-49b0-817f-4067e7f28100) | 415487908 | `ef992406b3e917f3c4cc52fbd85ca7a37e59d3b79f40df428e17feccf57d089c` |

HIVE 包 `pkgutil --check-signature` 显示 Developer ID Installer: Geek Mel (SPGHLBB4GS)，Apple 公证可信、签名时间 2026-12-02 06:32:36 UTC。归档包含 `melgeekhive-component.pkg`、Payload、Scripts 等；没有执行安装程序。原始文件保留在浏览器下载目录，不提交到代码库。当前证据来自固件，尚未具体分析桌面端内部实现。

## 直接的 MADE90 原生证据

以下偏移为 ZIP 内 `.mg` 文件的十六进制文件偏移，不是运行时内存地址。

| 偏移 | 明文证据 |
|---|---|
| `0x8157c` | `{"m":"v.oai.hid","p":{"k":"%s","act":%u,"ag":%d}}` |
| `0x815b0` | `{"m":"v.oai.hid","p":{"k":"%s","act":%u}}` |
| `0x815dc` | `v.oai.rad` JSON 事件 |
| `0x81694` 起 | `v.oai.thstatus`, `sys.version`, `lights.preview`, `device.status`, `v.oai.rgbcfg`, `host.focused_app` |
| `0x81730` | `{"result":"0.4.1-made90","id":` |
| `0x81750` | 同一 `0.4.1-made90` 版本的设备状态响应模板 |
| `0x81820` 起 | `svc_codex_thread`, `svc_codex_evt`, `AG00`…`AG05`, `ACT06`…`ACT12`, `ENC_CLK` |
| `0x81b20` 起 | `hid_dev_codex_control`, `hid_dev_control`, `hid_dev_keyboard`, `hid_dev_mouse` |

在偏移 `0x82380` 和 `0x82749` 两处观察到完全相同的 49 字节厂商定义 HID 描述符：

- Usage Page `0xFF00`, Usage `0x01`, Application collection。
- Report ID `6`。
- Input、Output、Feature 各有 63 个 8-bit 数据字段（报告 ID 另计）。
- Input usage `2`、Output usage `3`、Feature usage `4`。

另在 `0x823b4` 观察到独立的 `0xFF60/0x61` Raw HID collection：64 字节 Input、64 字节 Output。它与此前第三方灯光路径吻合，但不应与 Codex 通道混用。

这不仅是 HIVE 的物理键配置记录。官方 MADE90 固件具备与 Codex Micro 同名的运行时服务、JSON 事件、按键 ID、版本响应以及实际 HID collection 描述数据。固件静态观察不证明某个传输方式实际启用了这些描述符，也不证明所有服务在每个固件版本都按同一方式工作。

## 与原版 Micro 实测对照

[FreeMicro 协议文档](https://github.com/eliBenven/freemicro/blob/64258eb6cc3312a43f9f9f86d87e55e0b609ccc5/docs/PROTOCOL.md) 对原版实体 Codex Micro 0.4.1 记录相同 `0xFF00`、Report ID 6、63 字节 payload，`v.oai.hid` 和 `AG00`…`AG05`，`act=1` 按下、`act=0` 释放。其 macOS IOKit 接口和 USB/BLE 数据帧已有原版实体证据。MADE90 官方固件的 `0.4.1-made90`、消息模板、所有六个按键 ID 和描述符与该原版实测形成直接交叉证据。

因此，**可明确选择的工程路线是 MADE90 自身 Codex HID 通道 → Codex JSON 事件 decoder → DeckInput → AgentDeck → 三个 runtime**，而不是标准键/快捷键或复制原版 VID/PID。原版的分包标志、换行、不同传输方式的回调细节与实际 MADE90 枚举仍待验证。不要把原版的设备身份当 MADE90 的匹配规则。

输出优先研究固件同样具备的 `v.oai.thstatus`，以原版 per-Agent 灯光语义作为候选；另有此前 [独立 Raw HID 灯控证据](made90-raw-lighting.md)。两者在 MADE90 实际 Codex 配置下的效果仍待观察。

## AgentDeck 代码和验收

- `Sources/Made90CodexEvent.swift`：接受已解包的 compact JSON，按 `k=AG00…AG05` 映射六槽；使用原版实测的按下/释放规则。`ag` 不作为物理键身份，避免当前 Agent 和目标 Agent 混淆。拒绝命令键、不认识的键、旋钮和未知 act；不发送或审批。
- `Tests/Fixtures/made90-firmware-codex-synthetic-v1.json`：依据实际固件字符串和原版实测语义构造的 12 个按下/释放事件。不是物理抓包或 HIVE 验收样本。
- `DeckSignalTrace` 新增专用 synthetic 格式；将已解包 JSON 送入同一逻辑模拟和只读 T3 边界。
- 自动测试：六个模拟填充槽正确选中、拒绝其他事件、连接时输出离线灯光帧、不产生草稿或发送。实际 T3 回放：1 条真实会话、`readErrors=[]`、A1…A6 全部归一化通过、`readOnly=true`、`hiveVerified=false`。`./test.sh`、`./build.sh`、`git diff --check` 通过。

```sh
./dist/AgentDeck.app/Contents/MacOS/AgentDeck --replay-signals Tests/Fixtures/made90-firmware-codex-synthetic-v1.json --project /path/to/project
```

下一步硬件验证点是 MADE90 的特定模式和连接方式实际枚举、报告分包及按键实测，以及原生状态灯。HIVE 接受同一原生信号、真机按键与三种 runtime 完整双向链路尚未验证。此报告明确区分**有官方固件证据的可行路径**与**已真机验收的驱动**。
