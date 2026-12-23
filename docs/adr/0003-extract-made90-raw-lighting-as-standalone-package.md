# 将 MADE90 Raw HID 灯控拆分为独立开源的 `Made90Lighting` Swift Package

我们将 AgentDeck 内部的呈现层抽象为设备无关的 **Display Surface** 接口（同时移除旧版仿 Codex 键位的专属软件模拟器与 `--replay-codex-reports`），并将 MADE90 硬件的 `0xFF60` MelGeek Raw HID 灯控能力单独拆分为独立 GitHub 开源仓库 `TsichiChang/swift-melgeek-made90`（MIT 协议，提供 `Made90Lighting` Swift 库与 `made90ctl` 命令行工具），同时把 AgentDeck 从平铺 `swiftc` 构建迁移至 SwiftPM 直接依赖该包。

## Considered Options

- **从第一天就构建跨品牌通用可编程键盘开源框架**：放弃。在尚未接入第二款实体灯效硬件前，跨设备公共抽象容易流于空壳；将通用「状态快照 → **Display Surface**」接口留在 AgentDeck 内部、让 `Made90Lighting` 专注把 MADE90 `0xFF60` 硬件协议做深做纯，对社区更有直接复用价值。
- **用 Rust 等跨平台语言重写灯控守护进程，由 AgentDeck 通过 IPC 调用**：放弃。现有 macOS IOKit `0xFF60` 实现已完成真机有线验收与退出释放验证，重写既增加常驻进程复杂度又需重做全部硬件边界验收；Swift Package 附带 `made90ctl` CLI 同样可满足脚本与非 Swift 调用需求。
- **在灯控包内写死“数字区 1–6”或耦合 Agent 状态概念**：放弃。完全剥离 Agent / **Session** 业务语义，除 201 颗顶部光幕帧接口外，97 键整帧接口同时暴露原始灯珠索引（`0..<97`）与物理键位命名映射（如小键盘 `1–6`、主键盘 `1–6`、`F1–F12` 等 + 背景底色），允许任何上层应用自由选择任意物理按键作为指示灯。

## Consequences

- **职责切分**：`Made90Lighting` 只负责 MADE90 设备发现、`0xFF60` 握手接管/保活/释放、201 颗光幕及 97 键灵活键位 RGB 帧写入与 `made90ctl` 自检/控灯 CLI；「**Session** 状态 → 颜色与动态灯效编排」保留在 AgentDeck 的 MADE90 **Display Surface** 适配器内。
- **构建体系升级**：AgentDeck 引入 `Package.swift` 管理源码模块、测试与 `Made90Lighting` 依赖，[build.sh](/Users/ziqizhang/Repos/AgentDeck/build.sh) 保留 `.app` Bundle 组装与本地证书代码签名职责。
