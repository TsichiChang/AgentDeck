# AgentDeck

A native macOS control deck for T3 Code. No physical keyboard, vendor driver, HID entitlement, external API key, or cloud service required.

## 功能

- 通过本机 `t3` CLI 轮询多个已注册项目的真实会话；显示模型、状态、待处理请求数量和更新时间。
- 每页六个虚拟 Agent 槽位；轮询状态时保持顺序，多页展示更多会话，支持项目过滤、收藏及手动优先排序。
- 七个可编辑命令键和自定义指令；发送与新建会话都需要明确确认目标和内容。
- 可选全局快捷键 `Ctrl+Option+Command+1…6` 选择槽位、`Ctrl+Option+Command+D` 打开控制台。应用内 `Command+1…6` 选择槽位。
- 菜单栏入口、运行与待处理计数，可选系统通知。
- 虚拟 RGB、氛围灯跟随、配置档保存与切换。
- 本地配置持久化，断开连接时保留上次数据并标记过期，禁用对过期会话的指令发送。

## 本地构建与运行

要求 macOS 14+、Apple Command Line Tools（`xcode-select --install`）、已安装且运行的 T3 Code CLI。没有第三方依赖；构建脚本直接使用 `swiftc`，不要求完整 Xcode。

```sh
./build.sh
open dist/AgentDeck.app
```

第一次使用，进入「设置」，添加已在 T3 中注册的项目目录。若从 T3 项目内的开发目录运行，也可以指定默认项目：

```sh
open -a "$PWD/dist/AgentDeck.app" --args --project /path/to/project
```

也可设置 `AGENTDECK_T3` 来指定 CLI 路径。默认尝试 `~/.local/bin/t3` 等常见安装位置。

## 验证

```sh
./test.sh
# 只读探测真实 T3，不发送任何消息
./dist/AgentDeck.app/Contents/MacOS/AgentDeck --probe /path/to/project
```

测试覆盖槽位稳定性、同步预算、通知状态转换、配置迁移与保护、命令确认和 CLI 取消；所有发送行为测试使用本地模拟客户端或临时无副作用的模拟 CLI。实际只读探测使用 CLI `thread list` 和 `thread show --messages 0`。

## 架构

| 模块 | 职责与接口 |
| --- | --- |
| `Sources/Models.swift` | 会话、状态、设备无关输入 `DeckInput` 与灯光帧 `DeckFrame` |
| `Sources/SessionBoard.swift` | 六槽位、稳定排序、去重、分页、项目过滤和选择不变量 |
| `Sources/SessionSynchronizer.swift` | 通过 `refresh` 获取并合并会话快照，控制并发、详情预算、缓存和错误 |
| `Sources/CommandGate.swift` | 单次确认令牌、不可变目标、草稿及发送生命周期 |
| `Sources/Preferences.swift` | `PreferenceEdit` 类型化修改、兼容读取、约束校验、配置档及原子持久化 |
| `Sources/SessionTransitions.swift` | 独立记录可靠状态变化，忽略过期和含糊的运行状态，避免重复通知 |
| `Sources/T3Client.swift` | `T3Serving` 接口的本地 CLI adapter；直接参数调用、取消及超时 |
| `Sources/DeckStore.swift` | 主线程状态发布、模块协调、轮询生命周期和用户操作路由 |
| `Sources/DeckView.swift` | 窗口布局、标签导航、持续存在的界面草稿状态、确认对话框 |
| `Sources/DashboardView.swift` | 会话控制台、槽位、详情与指令输入 |
| `Sources/SettingsView.swift` | 命令编辑和设置界面，通过类型化配置接口修改 |
| `Sources/App.swift` | macOS 窗口、菜单栏、系统快捷键和通知权限 |

### 五轮架构优化

1. **领域状态**：`SessionBoard` 集中维护会话、槽位和选择，避免每个调用者重复维护一致性。
2. **同步调度**：`SessionSynchronizer` 集中处理列表与详情请求；同时最多 4 个 CLI 调用，每轮最多 12 个详情，优先可见槽位并轮换后台任务。
3. **命令生命周期**：`CommandGate` 确保确认只能执行一次，目标不随界面选择改变；CLI 取消会请求终止所属进程，不自动重试写请求。
4. **配置**：通过 `PreferenceEdit` 校验并持久化后才发布修改；兼容缺少字段的旧配置，对不可读文件拒绝覆盖。若配置损坏，请先备份或修复原文件再修改设置。
5. **状态观察与界面**：通知基线独立于显示状态，详情读取失败不会产生重复等待通知；拆分控制台与设置界面，根视图保留切换标签时的草稿状态；启动时只查询既有通知权限。

模块设计以小接口、高 depth 和 locality 为目标。`T3Serving` 是生产 CLI adapter 与测试 adapter 共用的 seam；未来实体键盘可通过 `DeckInput` / `DeckFrame` 接入，不影响会话管理。本项目不包含 HIVE 专有应用或资源，也不模拟真实 HID 设备身份。

## 第一版边界

- T3 CLI 已验证支持 `thread list/show/start/send`；没有直接列举项目、批准权限请求、拒绝权限请求、中断任务或重配运行中模型的公开命令。因此项目通过用户选择目录配置，权限确认、中断和模型调整留在 T3 原始会话中。待处理请求计数通过 `thread show --messages 0` 获取，每轮最多查询 12 个活跃/可见会话；未查询的请求数量显示未知。
- 线程打开使用 T3 返回的官方会话链接；其他情况回落到 `t3 app <project>`。链接实际打开位置取决于 T3 的客户端设置。
- 应用只在用户明确确认后发送指令，不自动审批、不中断正在运行的会话。CLI 的发送会按 T3 规则排队，超时不自动重试。
- 实体 MADE90、系统级虚拟 HID 以及实时实体 RGB 不在当前版本范围；界面中的 RGB 是虚拟预览。
- 本地构建使用 ad-hoc 签名，不是公证分发包。全局快捷键与通知默认关闭，用户可在设置中开启。配置存储于 `~/Library/Application Support/AgentDeck/preferences.json`，不在仓库内。应用不保存会话正文。
