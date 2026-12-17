# MADE90 实体 Codex 接入：首次使用与验收

状态：**实体 MADE90 有线 USB（Codex 模式 `0xFF00/0x01` + 顶部 201 颗光幕氛围灯 `0xFF60/0x61`）已在本机完成真机验收并接入 GUI。** 蓝牙（BLE）实测仅暴露标准 HID 集合，2.4GHz 接收器尚未实机验收。本页同时记录 2026-12-17 的实机枚举与验收证据。

## 首次使用

1. `./build.sh` 后运行 `open dist/AgentDeck.app`。在 AgentDeck 设置中添加已在 T3 注册的项目，确认应用能列出会话。控制的对象是 T3 托管会话（包括 T3 中的 Claude Code、Pi），目前不接管独立终端中的会话。
2. 首次建议只连接一把 MADE90，用 USB 数据线直连以减少不同传输的变量。在 HIVE 的「超控岛」选择 Codex 模式，保留默认 Agent 1–6 映射。不需要 AgentDeck 替换、更新键盘固件，也不需要为握手打开 Codex App。
3. 在 AgentDeck「设置 → 实体 MADE90」打开「启用 MADE90 原生键盘接入」。如 macOS 要求，给予输入监控权限；如仍显示未授权，按系统提示重启应用。默认不打开任何键盘或请求输入监控。
4. 看连接状态。收到 `0.4.1-made90` 后，按数字区 1–6，检查当前页对应的已占用槽位是否选中。实体灯须目视确认；“报告已交给系统”不代表灯光被固件接受。
5. 如需让候选的 `ACT06…ACT12` 原生键生成命令草稿，单独打开功能键选项。命令的人工确认留在 AgentDeck；设备不能自动发送或进行权限审批。

## 到货当天：独立验收工具

先完成步骤 2 的 USB 与 HIVE 模式设置。退出 AgentDeck GUI、HIVE、Codex App，再从仓库目录执行（无需 T3 会话）：

```sh
BIN=./dist/AgentDeck.app/Contents/MacOS/AgentDeck
# 不打开设备，只检查候选接口和权限
"$BIN" --made90-doctor
# 30 秒内只做版本握手与 Agent 键测试
"$BIN" --made90-check
# 可选：60 秒六色状态灯测试
"$BIN" --made90-check --seconds 60 --lights
# 可选：顶部 201 颗光幕氛围灯独立验证（蓝 → 琥珀 → 自动恢复原灯效）
"$BIN" --made90-ambient-check --seconds 4
```

等待出现版本已连接提示，然后每个 Agent 键按下并完全释放两次。终端即时输出 A1–A6 识别信息，最后输出 JSON（进度写 stderr）；无需创建或发送 T3 会话。默认不发送任何灯光报告，只有 `sys.version` 查询；`--lights` 显式启用六色测试（红、绿、蓝、黄、紫、青），必须目视确认。诊断退出后重新打开 GUI，即可在握手完成后同步真实 T3 状态色。

- `passed: true`（退出码 0）表示版本握手成功、同次连接的六键均至少识别两次、设备关闭完成；指定 `--lights` 时还要求状态报告交给系统成功。它不表示实体灯已观察，`physicalLightingVerified` 始终为 `false`。
- `passed: false`（退出码 1）表示检查未完成或失败。`candidateCount`、`inputMonitoringGranted`、`message`、`lastReportedVersion`、`lastProbeWriteError`、`selectedSlots`、`slotPressCounts`、`malformedReportCount`、`outputFailures` 等字段用于定位；可选字段在不可用时省略。`closed: false` 表示驱动关闭未在两秒内完成。`--seconds` 可设 1–120，默认 30 秒。
- 诊断与 GUI 共用同一 IOKit 控制器、版本握手和输入解码器；只记录 Agent 槽位计数，不收集普通键盘数据、不更改键盘配置、不读写 T3 或本地偏好设置。

## 识别与故障排查

- `--made90-doctor` 使用同一候选过滤逻辑，输出接口数量、当前进程的权限状态、相关型号/厂商接口元数据、collection 识别及拒绝原因，打开数始终为 `0`。可识别的 MADE90 型号即使 VID 不在候选列表也会列出来，但不会打开。终端启动进程的权限观察不替代 GUI 的授权结果。`--list-hid` 可列设备属性，均不捕捉按键或写报告。
- 未发现候选：检查数据线、Codex 模式；如果系统枚举的产品字符串、厂商标识或 collection 不符合当前固件证据支持的匹配规则，不发送任何报告。多个候选时不任意挑选。
- 握手超时：两个布局最多各尝试一次 `sys.version`。失败不发送灯色，不路由按键。先关闭可能占用设备的 HIVE/Codex/其他灯控，再重新启用接入或拔插。未验证 HIVE/Codex 同时运行或退出后设备是否始终保留运行模式。
- 灯光写入报错不使已验证的按键输入失效。可通过重新接入重试全帧；系统写入成功不证明实体灯色。顶部 201 颗氛围灯通过独立 Raw HID 接口（`0xFF60/0x61`）驱动，仅接管 `ambient` 灯区（掩码 `0x02`），关闭开关、将「氛围灯跟随」设为关闭或退出应用时发送 `0x85(0)` 交还键盘板载灯效。

## 2026-12-17 真机实测记录

- **蓝牙 BLE（`MADE90 PW-BT1`）**：`VID 0x3854 / PID 0x010E`、`Manufacturer: MelGeek`、`Transport: Bluetooth Low Energy`，仅暴露 1 个标准 HID 接口（鼠标/6KRO/NKRO/系统/多媒体，Report ID 6 为 1 字节标准键盘指示灯输出），未暴露 `0xFF00` Codex 或 `0xFF60` Raw HID 集合，`--made90-doctor` 拒绝原因为 `missingCodexCollection`。
- **有线 USB（`MADE90 PW-USB`）**：Codex 模式下枚举为 `VID 0x303A / PID 0x8360`、`Manufacturer: MelGeek`、`Product: MADE90 PW-USB`，同时暴露 4 个接口，包含完整 49 字节 `0xFF00/0x01`（Report ID 6，64B）与 `0xFF60/0x61`（64B Raw HID）。驱动对 `0x303A:0x8360` 同时校验 `MelGeek` 厂商名、`MADE90` 型号名与 collection，并继续通过 `0.4.1-made90` 版本握手排除原版 Work Louder 硬件。
- **有线传输与报文实测**：macOS USB `IOHIDDeviceSetReport` 需 64 字节 `.prefixed`（首字节 `0x06`）；固件回包以单字节 `\n`（`0x0A`）结尾，`Made90CodexWire` 现同时兼容 `\n` 与 `\r\n`。
- **握手与按键验收**：`--made90-check` 通过（`passed: true`、`closed: true`、`version: "0.4.1-made90"`、`outputLayout: "prefixed"`、`selectedSlots: [1,2,3,4,5,6]`、`allSixKeysRepeated: true`、`malformedReportCount: 0`）。
- **六键状态灯验收**：`--made90-check --lights` 发送 5 分片 `v.oai.thstatus`，固件返回 `{"result":{"ok":1}}`，实体数字区 1–6 目视确认亮灯。
- **顶部 201 颗光幕氛围灯验收**：`--made90-ambient-check --seconds 3` 通过（`passed: true`、`closed: true`、`target: "有线 USB"`、`packet[4]=0x00`、`ackTakeoverCount: 1`、`ackZonesCount: 1`、`ackFrameCount: 6/6`、`ackRejectedCount: 0`）；并发运行 `0xFF00` 与 `0xFF60` 无冲突；GUI 同步开启两路并设置「当前选中」跟随后双接口 `ClientOpened=Yes`、`SetReportErrCnt=0`。

## 实现与证据

- [实体控制器](../Sources/Made90HIDController.swift) 使用 IOKit：仅打开符合型号、厂商身份（含已实测的有线 `0x303A:0x8360` + `MelGeek`）、Codex collection 指纹的单个接口，以非独占方式打开。忽略普通键盘报告，只把 ID 6 的数据给 Codex 解码器。不启用键盘合成或写固件配置。
- [顶部氛围灯控制器](../Sources/Made90AmbientController.swift) 与 [Raw HID 编解码](../Sources/Made90LightingPreview.swift)：非独占打开 `0xFF60/0x61`，按有线 `0x00` / 2.4G `0x01` 目标位发送 `0x85` 接管、`0x83(0x02)` 仅选中顶部灯区、`0x86` 12 分片帧与 600ms 保活，校验固件 CRC ACK，关闭/退出时发送 `0x85(0)` 释放。
- [连接状态机](../Sources/Made90HardwareSession.swift) 要求来自候选设备、在握手时间内、带当前请求 ID 的 `0.4.1-made90` 响应。发现、写入系统成功、版本握手成功、实际显示灯光是不同状态。使用 [前期固件证据](made90-firmware-codex.md) 支持的通道和 [离线报告适配](made90-codex-offline-validation.md)。
- 本机实测：`--made90-doctor`（`candidateCount=1, ambientCandidateCount=1, openedDevices=0`）、`--made90-check`（`passed=true`）、`--made90-ambient-check`（`passed=true`）、`./test.sh`、`./build.sh` 全部通过。

## HIVE 桌面端补查

已用 `pkgutil --expand-full` 将此前从官网下载并核验签名的 HIVE macOS 2.1.12 安装包展开到独立临时目录，未安装或执行软件。主程序包含 `made90` 与 `made_dongle` 配置路径；`Resources/HiveRuntime/rcc/made90.rcc` 有该型号的 AI 键位配置向导（SHA-256 `ff961f11c9d7a7d7b385055fc0618cc63f84e835cede36ba57d604f0ef051087`）。在主程序、核心服务、灯控服务和 `libMelGeek.dylib` 的可打印字符串检查中未找到固件里的 `v.oai.hid` 或 `0.4.1-made90`。此结果不证明桌面端不存在原生消费路径，只是未提供独立真机枚举、事件或状态灯证据；不修改设备匹配规则，也不把 HIVE 配置功能当作对 AgentDeck 的实机验收。

## 真机验收清单

- [x] USB 下 macOS 能识别该设备且 `sys.version` 握手成功（`0.4.1-made90`，`prefixed` 64B，`\n` 行尾）。
- [x] 六个槽位 A1–A6 逐个识别通过（`--made90-check` `passed: true`）；普通输入不触发应用。
- [x] 实体六键状态灯（`v.oai.thstatus` 返回 `ok: 1`）目视确认亮灯；顶部 201 颗光幕氛围灯（`0xFF60/0x61`）接管、保活、释放及与 `0xFF00` 并发共存均已实机通过。
- [ ] 拔插或唤醒后重新握手并刷新状态，测试 HIVE 退出前后；普通键盘仍正常。
- [ ] 蓝牙已实测不暴露 `0xFF00`/`0xFF60`（仅标准 HID）；若计划使用 2.4G 接收器，需再单独验收。

实机有线核心链路已经验收通过；未勾选项（拔插/休眠恢复、2.4G 接收器）保持待验状态。
