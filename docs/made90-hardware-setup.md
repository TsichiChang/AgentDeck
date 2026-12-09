# MADE90 实体 Codex 接入：首次使用与验收

状态：**原生驱动、应用、首次联调工具与离线回归测试均已实现，可在到货当天直接接入验证。** 尚无实体 MADE90 真机验收，因此不是对实际 USB 握手、灯效或无线兼容性的保证。本页更新早期文档中“物理传输尚未实现”的历史状态，不改变早期测试的证据范围。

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
```

等待出现版本已连接提示，然后每个 Agent 键按下并完全释放两次。终端即时输出 A1–A6 识别信息，最后输出 JSON（进度写 stderr）；无需创建或发送 T3 会话。默认不发送任何灯光报告，只有 `sys.version` 查询；`--lights` 显式启用六色测试（红、绿、蓝、黄、紫、青），必须目视确认。诊断退出后重新打开 GUI，即可在握手完成后同步真实 T3 状态色。

- `passed: true`（退出码 0）表示版本握手成功、同次连接的六键均至少识别两次、设备关闭完成；指定 `--lights` 时还要求状态报告交给系统成功。它不表示实体灯已观察，`physicalLightingVerified` 始终为 `false`。
- `passed: false`（退出码 1）表示检查未完成或失败。`candidateCount`、`inputMonitoringGranted`、`message`、`lastReportedVersion`、`lastProbeWriteError`、`selectedSlots`、`slotPressCounts`、`malformedReportCount`、`outputFailures` 等字段用于定位；可选字段在不可用时省略。`closed: false` 表示驱动关闭未在两秒内完成。`--seconds` 可设 1–120，默认 30 秒。
- 诊断与 GUI 共用同一 IOKit 控制器、版本握手和输入解码器；只记录 Agent 槽位计数，不收集普通键盘数据、不更改键盘配置、不读写 T3 或本地偏好设置。

## 识别与故障排查

- `--made90-doctor` 使用同一候选过滤逻辑，输出接口数量、当前进程的权限状态、相关型号/厂商接口元数据、collection 识别及拒绝原因，打开数始终为 `0`。可识别的 MADE90 型号即使 VID 不在候选列表也会列出来，但不会打开。终端启动进程的权限观察不替代 GUI 的授权结果。`--list-hid` 可列设备属性，均不捕捉按键或写报告。
- 未发现候选：检查数据线、Codex 模式；如果系统枚举的产品字符串、厂商标识或 collection 不符合当前固件证据支持的匹配规则，不发送任何报告。多个候选时不任意挑选。
- 握手超时：两个布局最多各尝试一次 `sys.version`。失败不发送灯色，不路由按键。先关闭可能占用设备的 HIVE/Codex/其他灯控，再重新启用接入或拔插。未验证 HIVE/Codex 同时运行或退出后设备是否始终保留运行模式。
- 灯光写入报错不使已验证的按键输入失效。可通过重新接入重试全帧；系统写入成功不证明实体灯色。顶部氛围灯的独立 Raw HID 写入尚未接入应用。

## 实现与证据

- [实体控制器](../Sources/Made90HIDController.swift) 使用 IOKit：仅打开符合型号、候选厂商 ID、Codex collection 指纹的单个接口，以非独占方式打开。忽略普通键盘报告，只把 ID 6 的数据给 Codex 解码器。不复制其他设备的 USB 身份，不启用键盘合成或写固件配置。
- [连接状态机](../Sources/Made90HardwareSession.swift) 要求来自候选设备、在握手时间内、带当前请求 ID 的 `0.4.1-made90` 响应。发现、写入系统成功、版本握手成功、实际显示灯光是不同状态。使用 [前期固件证据](made90-firmware-codex.md) 支持的通道和 [离线报告适配](made90-codex-offline-validation.md)。
- 本机 `--made90-doctor`：`candidateCount=0, openedDevices=0`。`./test.sh`、`./build.sh` 通过。模拟测试验证身份排除、错误版本/旧请求/超时拒绝、备用布局、首次六槽状态帧、按键去重、断开清空及设置持久化。

## HIVE 桌面端补查

已用 `pkgutil --expand-full` 将此前从官网下载并核验签名的 HIVE macOS 2.1.12 安装包展开到独立临时目录，未安装或执行软件。主程序包含 `made90` 与 `made_dongle` 配置路径；`Resources/HiveRuntime/rcc/made90.rcc` 有该型号的 AI 键位配置向导（SHA-256 `ff961f11c9d7a7d7b385055fc0618cc63f84e835cede36ba57d604f0ef051087`）。在主程序、核心服务、灯控服务和 `libMelGeek.dylib` 的可打印字符串检查中未找到固件里的 `v.oai.hid` 或 `0.4.1-made90`。此结果不证明桌面端不存在原生消费路径，只是未提供独立真机枚举、事件或状态灯证据；不修改设备匹配规则，也不把 HIVE 配置功能当作对 AgentDeck 的实机验收。

## 真机验收清单

- [ ] USB 下 macOS 能识别该设备且 `sys.version` 握手成功。
- [ ] 六个已占用槽位逐个选择，短按、长按、释放、重按表现正确；普通输入不触发应用。
- [ ] 观察工作、等待、结束颜色，并对照 AgentDeck 状态，确认灯光确实显示而不只返回系统成功。
- [ ] 拔插或唤醒后重新握手并刷新状态，测试 HIVE 退出前后；普通键盘仍正常。
- [ ] 若计划使用 2.4G 或蓝牙，再分别验收它们，不能从 USB 结果自动推导。

软件已经具备上述验收所需的驱动、诊断和应用，不需要到货后从零开发。实机未通过的项目按诊断结果定位并修正，不将离线模拟结果当作硬件验收结果。
