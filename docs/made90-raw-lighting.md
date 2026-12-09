# MADE90 实际 Raw HID 灯控路径：第三方实测与离线编码

日期：2026-12-09。补充 [Codex 运行时互操作调查](made90-codex-runtime-path.md) 和 [HIVE 实现调查](made90-hive-implementation-research.md)。此前未找到 MADE90 专属第三方实时灯光接口；本轮发现两项明确针对 MADE90 的公开项目。**灯光输出路径已有设备专属证据，但 Codex 模式 A1–A6 输入仍未确认。**

## 1. 两项独立项目的证据

| 项目 | 作者报告的实际设备验证 | 证据限制 |
|---|---|---|
| [dsh-aura 0.2.6](https://github.com/Cenfugh/dsh-aura/tree/a14c1c4ebefd74a1d0015aeb5abbab0ffc31b7eb)（MIT） | macOS、MADE90 2.4GHz；201 颗顶部氛围灯可由 Agent 状态驱动、独立于按键背光，退出交还板载灯效。 | 未报告 Codex 模式 A1–A6 输入，亦未证明 Codex 与灯控同时运行；有线为 best-effort。 |
| [made90-lighting-studio](https://github.com/Yaolo86/made90-lighting-studio/tree/0fe8d9306d4a772b677af220d4d5647b7e0e20a4)（GPLv3） | Windows 11 x64，配对后的 MADE90 2.4GHz，298 灯位的实时确认帧、按键热区及灯带。 | 按键输入使用 Windows 普通 Raw Input 键盘集合，而不是 Codex Agent 原生事件；未报告 macOS 或其他传输实测。 |

两项是各自有源码和硬件实测声明的项目，不能将其视为 AgentDeck 本机实测，也不能假定它们的底层协议发现完全独立。源码核对通过 GitHub 正常公开读取，未执行或安装第三方软件。

### 设备与灯区

两项目一致指定 2.4G 接收器 `VID=0x3854, PID=0x0303`、厂商 Raw HID collection `usagePage=0xFF60, usage=0x61`。Windows 项目另检查产品名 `MADE90 PW-2.4G`，明确仅有该无线接口经过验证。灯区为 97 颗按键背光和 201 颗氛围灯，合计 298 灯位。此为第三方实测的候选匹配信息，不代表所有连接模式或 Codex 模式的设备身份。

- [dsh-aura 驱动](https://github.com/Cenfugh/dsh-aura/blob/a14c1c4ebefd74a1d0015aeb5abbab0ffc31b7eb/src/core/drivers/melgeek-hive.js)：Raw HID 灯光编解码、分块、应答检查、灯区选择、释放。
- [dsh-aura MADE90 档案](https://github.com/Cenfugh/dsh-aura/blob/a14c1c4ebefd74a1d0015aeb5abbab0ffc31b7eb/src/core/drivers/profiles/melgeek-made90.json)：实际已验证无线 VID/PID、灯区与灯珠坐标。
- [dsh-aura 真机 smoke](https://github.com/Cenfugh/dsh-aura/blob/a14c1c4ebefd74a1d0015aeb5abbab0ffc31b7eb/scripts/smoke-made90.mjs)：仅针对顶部氛围灯的生命周期测试。
- [Windows 灯控实现](https://github.com/Yaolo86/made90-lighting-studio/blob/0fe8d9306d4a772b677af220d4d5647b7e0e20a4/backend/made90_wireless.py)：明确匹配同一接收器，RGB 帧分块及确认机制一致，并在退出时释放灯控。
- [Windows 输入实现](https://github.com/Yaolo86/made90-lighting-studio/blob/0fe8d9306d4a772b677af220d4d5647b7e0e20a4/backend/made90_inputs.py)：订阅普通键盘 usage page 1 / usage 6，从 PC 扫描码转标准 USB usage，不包含 A1–A6 运行时解析。
- [物理键位图](https://github.com/Yaolo86/made90-lighting-studio/blob/0fe8d9306d4a772b677af220d4d5647b7e0e20a4/backend/panel/layout.json)：97 个按键背光灯位，数字区 1…6 对应灯位 82、83、84、64、65、66。只适用于这份物理布局，不表达 Codex 逻辑键事件。

## 2. 本项目实际离线验证

新增 `Sources/Made90LightingPreview.swift`：在 `DeckFrame` 与公开灯光协议之间实现纯 Swift 的离线编码。它没有设备 I/O，也不是完整 HID 驱动。

- `ambientOnly`：只生成 201 颗顶部氛围灯的数据，12 个 64 字节报告 payload。
- `fullPreview`：六个默认物理数字区灯位及氛围灯的整帧，共 298 个灯位、18 个报告 payload。其他按键灯位填黑，**不是保留原有灯效的 overlay**；不应该直接作为生产灯控发送。
- 校验槽位、颜色格式，按公开协议编码 RGB 数据、分块、CRC。报告 ID 与 payload 分开；不生成接管或释放操作，不接触设备。
- `./test.sh` 已验证边界包的完整数据与由 Python 标准库 `binascii.crc_hqx` 独立计算的参考向量一致，验证六个不同状态色、顶部灯区、异常输入拒绝。整个项目测试和 `./build.sh` 通过。

真实 T3 只读联调：通过原先观察的 HIVE 普通键 fixture 回放，输出 `sessionCount: 1`、`readErrors: []`、`hiveVerified: false`、`readOnly: true`。A1…A6 六个归一化逻辑输入均被接受；13 个已连接步骤的 `made90AmbientPreviewReportCount` 均为 12，断开时不输出灯光报告数量。由于当前项目只有一条真实会话，六槽选中测试仍依赖独立的六会话模拟用例。没有发送任何 T3 指令。

以上是基于第三方实测实现的**真实灯光格式离线测试**，不是实体灯已亮、设备已应答或 HIVE 已接受。没有把灯光 ACK 当作 Codex 按键事件。

## 3. 更新后的工程路径

```text
T3 / Claude Code / Pi 状态 → DeckFrame
  → MADE90 灯光编码（离线验证通过）
  → 受控 Raw HID 灯光传输（第三方已实机验证；AgentDeck 尚未实现）
  → 2.4G MADE90

MADE90 Codex 模式 A1…A6
  → 原生事件身份与语义（仍缺设备专属证据）
  → DeckInput → AgentDeck → T3 / 其他运行时
```

实际硬件接入时应优先从 macOS 下已有实测的独立氛围灯路径验证，检查同一接收器的产品名及 collection，使用用户明确启用的灯控会话，确保与 HIVE/Codex 的访问兼容、错误后释放或恢复板载灯效。不得把整帧黑色填充当作保留普通按键背光，也不得用灯效回包推导按键格式。专有输入路径应通过厂商支持资料、真实设备观察或有出处的可复现原生事件样本另行确定。

对于用户要求的专有模式完整通信，当前收敛到两个未完成的硬件验收点：原生 A1–A6 及按下/释放语义；专有输入与独立灯控能否同时运行。三个软件运行时入口已另行验证（见 [运行时调查](agent-runtime-integration.md)）。本轮不能把普通键数据或灯光输出证据当成这两个验收项通过。

## 4. 原生按键调查的剩余阻塞

- 补查 [microbridge](https://github.com/DevVig/microbridge)（含实验性的 paired T3 支持）、[pi-codex-micro](https://github.com/jal-co/pi-codex-micro)、[AgentController 的 Codex 兼容 ADR](https://github.com/gantrol/AgentController/blob/main/docs/adr/0002-codex-micro-native-compatibility.zh-CN.md) 与 [M5Stack Core2 Codex Micro](https://github.com/ZyoungInc/codex-keyboard)。它们分别针对原版 Work Louder 硬件、快捷键或其他实验控制器，并未证明 MADE90 的实际原生输入协议。
- [官方 MADE90 固件 V1.0.6](https://download.melgeek.cn/d/28e18e17-a7f0-4901-b97f-6bdf275ade0d) 页面明确链接 `DRIVER_MADE90_FW_1.0.6_HW_1.0.1_20261027195245.zip`。普通 HTTPS GET 返回 HTTP 403、0 字节，无法检查归档；没有绕过拒绝或执行、刷写固件。与此前 HIVE 桌面安装包的 403 一样，这条静态分析路径暂不可用。
- 用户随后提供 [中文官方下载页](https://www.melgeek.cn/download)，其页面实际嵌入 `https://download.melgeek.cn?lang=zh`。公开目录版本 47（2026-12-07 发布）列出 Apple Silicon 资源 `0e101576-c6b6-49b0-817f-4067e7f28100`（与此前相同）、Intel 暂无、Windows 资源 `bef9d315-fbc6-49e0-b23b-cad2bdbb4a4c`（目录显示 2.1.10，实际跳转名 2.1.12_5）及相同 V1.0.6 固件资源。Windows 安装包正常 GET 也返回 403、0 字节。中国区 [HIVE Web](https://hive.melgeek.cn/) 确有不同发布版本，公开入口列出了 `made90ModeTransition-Cgv_P9BA.js` 与 `KBDevKey.version-BIZPh_YG.js`；其公开 CDN 资源普通 GET 同样返回 403，未取得模块内容。仅从文件名不能推导原生按键协议。
- 目前没有已连接的 MADE90，未找到可公开复现的真实 MADE90 Codex 输入记录，也未找到官方支持的无设备原生事件测试入口。输出协议的确定无法替代输入协议的真实性验证。
