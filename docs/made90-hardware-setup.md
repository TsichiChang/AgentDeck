# MelGeek MADE90 实体硬件设置与诊断指南（普通模式 `0xFF60` Raw HID）

AgentDeck 通过独立开源 Swift Package [`swift-melgeek-made90`](https://github.com/TsichiChang/swift-melgeek-made90)（模块 `Made90Lighting`）驱动 MelGeek MADE90 的 **`0xFF60 / 0x61` Raw HID 光学通道**，在键盘保持日常**普通模式**下提供两层互补的物理状态反馈：

1. **顶部 201 颗氛围光幕（默认主反馈面）**：将跨四端 **Harness**（Claude Code、Codex、Antigravity (AGY)、Pi）的全部活跃 **Session** 蒸馏为**单一全局最高优先级状态**（默认：`error` 红闪 > `waiting_input` 琥珀快呼吸 > `working` 蓝光往返 > `finished` 绿柔呼吸 > `idle` 白柔呼吸或归还原厂灯效）。
2. **可选 97 键矩阵状态灯模式（默认关闭）**：日常保持关闭以保留键盘板载按键背光；按需开启后，仅为已绑定 `Attention Queue` 或空间锚点（**Anchor**）的物理指示键点亮实时状态色，其余未绑定按键铺设统一的静默暗底色。

> [!TIP]
> **零权限、零模式冲突**：`0xFF60` 属于厂商自定义 Raw HID 灯控集合而非标准键盘输入集合，因此**无需 macOS「输入监控」权限**，无需在 MelGeek HIVE 切换到 Codex 固件模式，也不会与同时运行的 ChatGPT / Codex 桌面端或 MelGeek HIVE 争抢设备。架构背景详见 [`adr/0001-drop-codex-hid-for-raw-lighting-and-global-hotkeys.md`](adr/0001-drop-codex-hid-for-raw-lighting-and-global-hotkeys.md)、[`adr/0003-extract-made90-raw-lighting-as-standalone-package.md`](adr/0003-extract-made90-raw-lighting-as-standalone-package.md) 与 [`adr/0004-replace-six-slot-paging-with-attention-queue-anchors-and-layered-surfaces.md`](adr/0004-replace-six-slot-paging-with-attention-queue-anchors-and-layered-surfaces.md)。

---

## 1. 连接方式与传输要求

- **支持传输**：**有线 USB**（目标位 `0x00`）与 **2.4G 无线接收器**（目标位 `0x01`）。
- **蓝牙限制**：蓝牙（BLE，`MADE90 PW-BT1`）固件仅向 macOS 暴露标准键盘/多媒体 HID 集合，不暴露 `0xFF60` Raw HID 接口，无法进行软件灯控（普通蓝牙打字与 `F13–F20` 全局热键仍正常可用）。
- **单设备保护**：为避免误写多把同型号设备，检测到超过 1 个匹配的 MADE90 `0xFF60` 接口时将暂停自动接管并提示仅保留单把连接（例如拔下未使用的 2.4G 接收器或 USB 线其一）。

---

## 2. 设置顶部灯带

1. 运行 `./build.sh && open dist/AgentDeck.app` 打开 AgentDeck。
2. 在「灯光」页将「灯效模式」设为「跟随会话状态」，开启「同步到键盘」。也可以按 `⌘,`，在「键盘灯光」中开启「同步会话灯效」。
3. 选择灯效方案。可在「状态优先级」调整顺序、颜色和动效。
   - **默认**在异常时红灯闪烁 5 次，等待输入时黄灯快速呼吸，工作时蓝光往返，待验收时绿灯呼吸，空闲时白灯慢速呼吸。
   - **静谧专注**将亮度设为 80%，空闲时恢复原厂灯效。
   - **极简纯色**让各状态保持常亮，只有异常时闪烁 3 次。
4. 如果同时启用了「用按键显示状态」，关闭灯带同步或进入「静谧专注」的空闲状态时，顶部灯带熄灭，按键仍显示状态。关闭两项控制或退出 AgentDeck 后，键盘恢复原厂灯效。

---

## 3. HIVE 普通模式改键（`F13–F20`）与 97 键矩阵状态灯联动

无需切入私有的 Codex 固件模式，即可将 MADE90 任意顺手按键打造为跨端 Agent 物理快捷键与实时状态指示灯：

1. **在 MelGeek HIVE（普通模式）映射单键（可选）**：
   - 将闲置物理按键（如小键盘区、右侧功能列或顶部功能键）改键为 **`F13–F20`**。
   - *技术说明*：macOS 原生免权限全局热键 API（Carbon `RegisterEventHotKey`）仅支持 `<= 0x7E` 的虚拟键码，原生涵盖 **`F13–F20`** 单键；若通过外部键位映射工具将 `F21–F24` 映射至 `<= 0x7E` 的有效虚拟键码，AgentDeck 录制器同样兼容识别。直接输出 `> 0x7E` 键码的裸 `F21–F24` 会给出明确引导提示。
2. **录制全局快捷键**。在「设置 → 快捷键与通知」开启「启用全局快捷键」，为「下一条待处理」「搜索会话」或 T3 侧边栏会话录制快捷键。要直接打开常用工作区或会话，请在「设置 → 工作区与快捷入口」添加入口，并在对应行录制快捷键。
3. **配置指示键**。在「设置 → 键盘灯光」或主窗口「灯光」页开启「用按键显示状态」，选择「其他按键底色」。在快捷键或快捷入口旁点击「指示键」，选择以下方式。
   - **自动**会匹配能直接识别的单键，例如数字小键盘上的按键。组合键默认不点亮。
   - **不点亮**让该按键保持底色。
   - **手动指定按键**适用于组合键，以及在 HIVE 中改为 `F13–F20` 的按键。选择它在 MADE90 上的实际位置，例如 `Num0` 或 `PgUp`。多个入口共用一个按键时，按键显示优先级最高的状态。

---

## 4. 命令行只读诊断与硬件自检

在终端运行前请务必附带诊断参数（不带参数直接执行二进制会启动完整 GUI 应用）：

```sh
BIN=./dist/AgentDeck.app/Contents/MacOS/AgentDeck

# 1. 只读列出当前 macOS 可见的全部 HID 接口元数据（openedDevices 恒为 0）
"$BIN" --list-hid

# 2. 只读诊断 MADE90 0xFF60/0x61 Raw HID 候选接口与传输目标（openedDevices 恒为 0）
"$BIN" --made90-doctor

# 3. 运行 4 秒顶部 201 颗氛围光幕四态动效自检（空闲 → 工作中 → 等待输入 → 异常），校验固件 CRC ACK 并在退出时自动释放回原厂灯效
"$BIN" --made90-ambient-check --seconds 4
```

此外，底层硬件包 [`swift-melgeek-made90`](https://github.com/TsichiChang/swift-melgeek-made90) 还提供独立的 `made90ctl` CLI 工具（支持 `doctor`、`list`、`keys`、`test-ambient`、`test-keys` 等底层硬件调测命令）。

### 常见排障

- **`--made90-doctor` 中 `candidateCount: 0`**：检查是否使用有线 USB 数据线（非仅充电线）或 MelGeek 2.4G 接收器连接；蓝牙 BLE 模式下无 `0xFF60` 接口属固件正常行为。
- **提示「检测到多台 MADE90」**：通常为有线 USB 与 2.4G 接收器同时插在同一台 Mac 上，拔除其中一个即可自动恢复唯一接管。
- **校验逻辑与实现源码**：
  - 硬件 `DisplaySurface` 适配器与 CLI 自检：[`Sources/AgentDeckRuntime/Made90LightingAdapter.swift`](../Sources/AgentDeckRuntime/Made90LightingAdapter.swift)
  - 201-LED 空间波形与跨态平滑过渡引擎：[`Sources/AgentDeckRuntime/Made90AmbientAnimator.swift`](../Sources/AgentDeckRuntime/Made90AmbientAnimator.swift)
  - 灯光规则、预设与 97 键底色配置：[`Sources/AgentDeckDomain/LightingConfig.swift`](../Sources/AgentDeckDomain/LightingConfig.swift)
  - 灯光工作室与共享 97 键配置卡片：[`Sources/AgentDeckUI/LightingView.swift`](../Sources/AgentDeckUI/LightingView.swift)
  - 全局热键录制判定与三态逻辑灯位模型：[`Sources/AgentDeckDomain/HotkeyModels.swift`](../Sources/AgentDeckDomain/HotkeyModels.swift) 与 [`Sources/AgentDeckDomain/DeckKeyCode.swift`](../Sources/AgentDeckDomain/DeckKeyCode.swift)
  - `0xFF60` 底层协议逆向记录：[`docs/made90-raw-lighting.md`](made90-raw-lighting.md)

---

## 附录：2026-12-17 真机 USB / BLE 枚举与协议验证基线（历史硬件证据）

> [!NOTE]
> 以下记录 2026-12-17 在实体 MelGeek MADE90 上的首次 IOKit 枚举与固件应答实测证据。其中早期实验过的 `0xFF00` Codex 模式通道已根据 [`adr/0001-drop-codex-hid-for-raw-lighting-and-global-hotkeys.md`](adr/0001-drop-codex-hid-for-raw-lighting-and-global-hotkeys.md) 与 [`adr/0003-extract-made90-raw-lighting-as-standalone-package.md`](adr/0003-extract-made90-raw-lighting-as-standalone-package.md) 正式退役，仅保留关于物理接口拓扑与 `0xFF60` Raw HID 的实机结论供硬件维护参考。

- **蓝牙 BLE（`MADE90 PW-BT1`）**：枚举为 `VID 0x3854 / PID 0x010E`、`Manufacturer: MelGeek`、`Transport: Bluetooth Low Energy`，仅暴露 1 个标准键盘/多媒体 HID 接口，不暴露 `0xFF60` Raw HID 集合。
- **有线 USB（`MADE90 PW-USB`）与 2.4G（`MADE90 PW-2.4G`）**：普通模式有线枚举 `VID 0x3854`（Codex 模式下曾观察到 `VID 0x303A / PID 0x8360` 兼容枚举，仍携带 `Manufacturer: MelGeek`、`Product: MADE90 PW-USB` 字符串与完整 64B `0xFF60 / 0x61` Raw HID 接口）；`Made90Lighting` 同时校验 `MelGeek` 厂商/产品指纹与 `0xFF60 / 0x61` 64B 集合，确保排除非 MelGeek 设备（如原版 Work Louder 硬件）。
- **`0xFF60` 固件应答与释放实测**：实机运行 `--made90-ambient-check` 验证通过（`passed: true`、`closed: true`、`target: "有线 USB"`、`packet[4]=0x00`、`ackTakeoverCount: 1`、`ackZonesCount: 1`、`ackFrameCount > 0`、`ackRejectedCount: 0`、`SetReportErrCnt: 0`），关闭与退出时 `0x85(0)` 立即恢复键盘板载原生灯效。
