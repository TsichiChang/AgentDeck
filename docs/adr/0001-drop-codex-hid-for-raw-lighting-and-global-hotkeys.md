# 弃用 MADE90 Codex 专有 HID 协议，改用 Raw HID 灯控与全局快捷键输入

尽管 MADE90 固件原生内置了 OpenAI Codex Micro 兼容的 `0xFF00` HID 通道（支持 `AG00–AG05` 按键上报与 `v.oai.thstatus` 六键状态灯）且已完成真机有线验收，我们决定在 AgentDeck 中彻底移除 `0xFF00` Codex 协议实现：按键输入统一改为可配置的 macOS 全局快捷键（推荐在键盘普通模式下将专属键映射为 `F13–F20` 单键——macOS Carbon 零权限原生虚拟键码上限 `<= 0x7E`；若使用映射器将 `F21–F24` 重映射至 `<= 0x7E` 虚拟键码或使用常规修饰组合键亦完全兼容），MADE90 灯光输出统一走独立的 `0xFF60` MelGeek Raw HID 协议（支持「仅顶部 201 颗光幕」与「201 颗光幕 + 97 键整帧状态灯」两档模式）。这样用户无需开启键盘的 Codex 模式，彻底消除同时打开 ChatGPT / Codex 桌面端时的按键抢占与灯色覆写冲突。

## Considered Options

- **继续使用 MADE90 `0xFF00` Codex 模式传输按键与六键状态灯**：放弃。一旦用户打开 ChatGPT / Codex 桌面客户端，客户端会自动连接同一 `0xFF00` 接口覆写按键灯并同时响应 A1–A6 物理按键，导致 AgentDeck 与 Codex 无法并存使用，违背跨 **Harness** 调度台同时调度 Codex 的核心定位。
- **退出 Codex 模式后，按 VID/PID 非独占监听 MADE90 标准 HID 键盘接口（`0x01/0x06`）读取数字键**：放弃。macOS 非独占 HID 监听无法吞掉系统按键事件，按下数字区 `1–6` 切会话的同时会向当前焦点编辑器输入字符 `1–6`；若改用 `kIOHIDOptionsTypeSeizeDevice` 独占接管整把键盘并由软件重放普通打字，则在进程异常退出时会导致键盘失灵且权限侵入过重。
- **全局快捷键输入 + `0xFF60` Raw HID 双档灯控**：采纳。全局快捷键由系统级拦截吞键（配合 `F13–F24` 单键映射无需按组合键，且无需「输入监控」权限、不绑定单一品牌键盘）；`0xFF60` 属于厂商自有灯控通道，Codex 客户端完全不访问，两者并存零冲突。

## Consequences

- **硬件模式前置变化**：MADE90 用户日常保持键盘在**普通模式**而非 HIVE「超控岛 Codex 模式」，从根源上避免触发 Codex 桌面端的专有硬件接管。
- **97 键整帧接管约束**：`0xFF60` 的按键灯区（掩码 `0x01`）是 97 键整帧 RGB 下发而非单 6 键叠加；默认推荐仅接管顶部 201 颗光幕（掩码 `0x02`）以保留原厂按键背光，开启按键状态灯模式时需由软件为未绑定 **Anchor** 或待处理触发的其余按键填充统一静默底色，并在关闭或退出时发送 `0x85(0)` 交还板载灯效。
- **代码清理**：移除仓库内全部 `Made90Codex*`、`Made90HIDController`、`Made90HardwareSession`、`Made90ArrivalCheck` 及 `--replay-codex-reports` 等 `0xFF00` 专属代码与命令。
