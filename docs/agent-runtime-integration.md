# T3 / Claude Code / Pi 控制端可行性验证（历史存档）

> [!IMPORTANT]
> **历史研究存档（已被 ADR 取代）**：本文档记录 2026-12-09 早期的运行时可行性摸底（当时曾设想以 T3 CLI 轮询和固定 6 槽模型为主路径）。当前生产架构已确立内置 [`Vendor/agent-monitor`](../Vendor/agent-monitor) 为四端 **Harness**（Claude Code、Codex、Antigravity (AGY)、Pi）规范六态的唯一观测真相源，通过公开 CLI / URL Scheme 路由各会话 **Host**，并将 T3 Code 收敛为可选 **Host** 与 **Host Action** 提供方。现行架构决策请以 [`adr/0001-drop-codex-hid-for-raw-lighting-and-global-hotkeys.md`](adr/0001-drop-codex-hid-for-raw-lighting-and-global-hotkeys.md)、[`adr/0002-delegate-observation-to-agent-monitor-and-route-by-host.md`](adr/0002-delegate-observation-to-agent-monitor-and-route-by-host.md)、[`adr/0003-extract-made90-raw-lighting-as-standalone-package.md`](adr/0003-extract-made90-raw-lighting-as-standalone-package.md) 和 [`adr/0004-replace-six-slot-paging-with-attention-queue-anchors-and-layered-surfaces.md`](adr/0004-replace-six-slot-paging-with-attention-queue-anchors-and-layered-surfaces.md) 为准。

日期：2026-12-09。此报告仅验证软件运行时控制面，不宣称 MADE90 原生 HID 已验证。设备接口调查见 [MADE90 HIVE 实现](made90-hive-implementation-research.md)。

## 推荐架构

```text
MADE90 Codex 模式（原生协议仍待验证）
  ↕ 可验证的设备 adapter
DeckInput / DeckFrame
  ↕ AgentDeck 会话槽位与命令确认
  ├─ T3 CLI：T3 托管的 Claude Code、Pi 等会话
  ├─ 独立 Claude Code：公开 agents --json / 生命周期 hooks
  └─ 独立 Pi：受管 RPC 进程 / 交互进程内 opt-in extension
```

设备只关心六个槽位和归一化状态，代理运行时只关心会话 ID、状态和用户确认过的操作。不能把 HID 报告与代理厂商的 API 耦合，也不需要另建新的模型推理服务。优先通过已有 T3 adapter 接入由 T3 托管的不同提供方；仅在确实需要控制独立终端进程时增加单独的 backend。

## 1. T3：已有生产 adapter，提供方无关

本机 `t3 v0.1.13` 的公开帮助：`t3 thread list --help`、`t3 thread show --help`、`t3 thread start --help`、`t3 thread send --help`。

- `thread list --project ... --json` 获取会话；返回 `providerInstanceId`、`model`、状态等字段。`thread show ... --messages 0 --json` 读取详情。
- `thread start --provider <provider instance id> --model <slug> ...` 支持选择运行时，`--option` 可选；当前 AgentDeck 新建使用项目默认模型。
- `thread send ...` 向指定现有会话发送，忙时进入下一轮，不会中断。命令须经过 AgentDeck `CommandGate` 明确确认。
- T3 的当前本机提供方配置已通过宿主公开能力查询观察到 `claudeAgent` 和 `pi` 均可运行子任务。没有为验证而启动新模型请求。
- 实测：当前项目 `thread list` 返回 1 条 `providerInstanceId=claudeAgent` 的会话；已有 [HIVE UI 样本回放](made90-signal-research.md#7-后续实际验收2026-12-09) 成功读取真实 T3、无读错误、未发送。由于当前项目只有一会话，尚无真实 T3 Pi 会话验证；六槽映射通过模拟 T3 测试。

因此 T3 是最少代码的一体化路径：键盘选择的是 thread 而非模型厂商。不能把本次 T3 的提供方配置可用性等同于已测试了 Pi 写入或创建操作。

## 2. 独立 Claude Code：已实测状态列表

本机 `Claude Code 2.1.340`：`claude agents --help` 明确 `--json` 输出活动交互/后台会话 JSON，可选 `--cwd` 和 `--all`（包含已完成的后台会话）。

本机只读测试（只输出计数、字段名及状态统计，不记录会话正文或 ID）：

```sh
claude agents --json --cwd /path/to/project
```

在当前工程观察到 **2 条活动会话，状态均为 `busy`**；输出字段为 `cwd, kind, name, pid, sessionId, startedAt, status`。这是直接可用的独立 Claude Code 状态数据源。不要把它与 T3 管理的同一底层会话重复占用两个槽位，默认应按显式 backend 选择管理。

本机帮助同时确认 `claude --bg`、`claude attach <id|name>`、`claude logs <id|name>`、`claude stop <id>` 等后台会话控制途径；`--resume`、`--input-format stream-json`、`--output-format stream-json` 可用于受管会话或恢复。只读测试未启动、附着、中断或发送任何会话。

[Claude Code 官方 hooks 参考](https://code.claude.com/docs/en/hooks) 支持以下更细的事件，在用户显式安装/启用的 observer 中仅消费 `session_id`、`hook_event_name` 等必要字段：

| Hook | 状态含义 |
|---|---|
| SessionStart | 已开始或恢复，等待下一事件 |
| UserPromptSubmit | 工作中 |
| PermissionRequest | 等待用户决定 |
| Stop | 响应结束 |
| StopFailure | 失败 |
| Notification | 视类型显示提醒；不一律视作请求 |
| SessionEnd | 结束、断开 |

observer 不返回审批决定或修改工具输入、结果，不默认记录提示词或工具参数；不修改全局配置。Hooks 是通知，不是外部可写的交互会话控制 API。对独立会话，第一版可支持状态、选择及打开/附着用户选择的后台会话；发指令需使用已受管的进程或公开 SDK/CLI、人工确认。不能用 hook 伪造批准或冒充正在运行的用户会话。

## 3. 独立 Pi：已实测 RPC 状态返回

本机 `pi 1.8.0`。第一方文档：[RPC](https://github.com/earendil-works/pi/blob/main/packages/coding-agent/docs/rpc.md)、[RPC commands](https://github.com/earendil-works/pi/blob/main/packages/coding-agent/docs/rpc-commands.md)、[JSON events](https://github.com/earendil-works/pi/blob/main/packages/coding-agent/docs/json.md)、[Extensions](https://github.com/earendil-works/pi/blob/main/packages/coding-agent/docs/extensions.md)。

RFC 风格的 JSON 行协议：应用拥有 Pi 子进程，通过 stdin/stdout 发送带 id 的命令和接收响应/事件；文档确认 `get_state`、`prompt`、`switch_session`、`abort` 等命令。持续运行的终端 Pi 不等于可外部直接附着的 RPC 进程。

实测只启动独立的离线临时进程，`--agent-dir` 指向临时目录，禁用扩展、MCP、skills、tools、上下文、prompt templates、themes、项目自动信任文件，不保存 session。仅发出一条 `get_state` 请求，未进行模型调用：

```json
{"id":"agentdeck-readonly-test","type":"get_state"}
```

返回（仅必要字段）：

```json
{"type":"response","command":"get_state","success":true,"hasSessionId":true,"isStreaming":false,"pendingMessageCount":0}
```

正常结束测试子进程并清理临时目录。

- `agent_start` → running；`agent_end` 可能还有队列/重试，不能直接判为完成；`agent_settled` → 已稳定，关注 `aborted`、错误等。扩展 UI `ui_prompt_start/end` → 等待/恢复；`session_start` 与 `session_shutdown` → 生命周期。
- 已运行的独立 Pi 终端可通过显式安装并 `/reload` 的 extension 使用 `pi.on()`、`ctx.sessionManager.getSessionId()` 和公开 UI/命令 API；不自动读取其他终端的键入，也不默认响应审批对话框。未安装任何 extension，此路径基于官方 API 文档。
- 必须由用户授权接管/启动的 Pi 进程才能走 RPC `prompt` 等写入，保持命令确认；此次只读实测验证了协议及状态查询，不验证写入。

## 4. 验收层级

| 路径 | 当前证据 |
|---|---|
| AgentDeck 通用逻辑输入 → T3 | 已通过真实只读和模拟写入保护测试 |
| T3 选择 Claude / Pi 提供方 | CLI 明确支持，当前环境两者均已配置；当前项目 Claude 会话实读，Pi 新建/写入未验证 |
| 独立 Claude Code 状态数据源 | `claude agents --json` 真实只读实测 |
| 独立 Claude Code 细粒度状态、发送 | 官方 hook 与受管会话接口；待实现和授权测试 |
| 独立 Pi RPC 状态数据源 | 真实离线 `get_state` 实测 |
| 独立 Pi 运行时事件和发送 | 官方 RPC/extension 事件与命令；待实现和授权测试 |
| MADE90 Codex 模式输入/灯光 | 仍需证据支持的设备 adapter；普通键 HIVE 样本不能替代原生协议 |

结论：三种运行时在 AgentDeck 软件控制面上已有可行入口，其中 T3 控制链路存在、独立 Claude 和 Pi 状态入口均已独立实测。真正共享的缺口是 MADE90 Codex 模式的硬件运行时协议，而非三个 Agent 厂商的状态接口。保持单一设备 adapter、通用状态归一化和操作确认，不因换 Agent backend 而重复实现硬件层。
