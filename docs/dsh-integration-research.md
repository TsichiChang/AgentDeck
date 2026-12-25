# 在 AgentDeck 里分别查看 DeepSeek Harness Web 和 Desktop 会话

两端共用一个只读插件，分别上报会话和待处理请求。关闭 T3 集成后，控制台、菜单栏、待处理队列和灯效仍可使用。

## 分别接入 Web 和 Desktop

打开「设置 → 接入 Agent」，在需要的客户端旁点「预览」核对路径，再点「接入」。批量接入会包含两端。

| 设置项 | 默认配置文件 | 如何生效 |
| --- | --- | --- |
| [DeepSeek Harness Web](https://github.com/deepseek-ai/deepseek-harness/blob/dsh-v0.3.0-rc.4/apps/cli/README.md#profiles) | `~/.dsh/profiles/web/cordis.patch.yml` | 下次运行 `dsh web`。去掉此前用于加载监控插件的 `--patch`，避免重复加载 |
| [DeepSeek Harness Desktop](https://github.com/deepseek-ai/deepseek-harness/blob/dsh-v0.3.0-rc.4/apps/desktop/README.md) | `~/.dsh/profiles/desktop/cordis.patch.yml` | 完全退出并重新打开应用。[Desktop Host](https://github.com/deepseek-ai/deepseek-harness/blob/dsh-v0.3.0-rc.4/apps/desktop-host/src/index.ts) 自动加载配置，无需命令行工具 |

[接入程序](../Vendor/agent-monitor/src/setup/dsh.js)只把插件的绝对路径写入所选客户端的配置。设置页展示配置状态。客户端上报会话后，控制台会显示对应的「DSH Web」或「DSH Desktop」筛选项。审批和提问在原客户端处理，完成后可在 Deck 点选会话清除待验收提醒。

- **核对目录**。如果自定义了 `DSH_HOME`，AgentDeck 启动时也要能读到同一个环境变量。展开「配置详情」确认路径。自定义 `AGENT_MONITOR_SOCKET` 时也要让两端使用相同的值。
- **更新或移除**。已有文件写入前会备份到 `~/.agent-monitor/backups/`。插件路径变化时点「更新」。点「移除接入」只移除受管项。若文件由接入程序创建且没有其他内容，卸载时会删除这个文件。
- **处理配置冲突**。遇到符号链接、无法解析的 YAML、同名插件或手动改过的受管项时，接入程序会跳过写入。请检查提示中的文件，保留需要的自定义项，再重试。
- **临时使用 Web 插件**。Web 尚未接入时，展开「配置详情」复制仅本次生效的启动命令。无需额外启动监控进程。

## 让新工具直接出现在控制台

原来的 Swift 枚举只认识四种工具。即使监控层已输出合法的 `dsh` 会话，解码时仍会丢弃它。枚举还同时决定安装检查范围，加入一个只读插件会导致整批检查报错。

现在 [`DeckHarness`](../Sources/AgentDeckDomain/DeckHarness.swift) 按[协议](../Vendor/agent-monitor/schemas/v1/common.schema.json#L67-L72)校验标识。[筛选项](../Sources/AgentDeckDomain/DisplaySurface.swift)来自实际会话。未登记的工具用标识显示，默认仅展示状态。

[`src/harnesses.json`](../Vendor/agent-monitor/src/harnesses.json) 补充工具名称和可选能力。接入另一个只读插件时，只需让它上报符合协议的事件。需要友好名称、启动命令或额外宿主能力时再补清单，按 [README](../README.md#同步内置-agent-monitor) 同步内置副本。

| 清单字段 | 使用方式 |
| --- | --- |
| `displayName`、`shortLabel` | 在设置、控制台和菜单栏显示名称 |
| `setup`、`scan` | 分别启用已有的配置管理和主动扫描实现。插件推送不依赖这两项 |
| `setupHint`、`launch`、`usesCLI` | 设置页说明配置生效方式，可选提供启动命令。`usesCLI: false` 表示无需检测命令行工具 |
| `dshProfile` | 指定 DSH 的配置目录名，插件根据同一字段辨认接入来源 |
| `processHost`、`nativeID`、`driverAliases`、`desktopHost` | 允许识别宿主进程，并按需提取原生会话 ID、匹配驱动别名和桌面客户端 |

## 保持 DSH 只读，隔离 T3 路由

按 [ADR 0002](adr/0002-delegate-observation-to-agent-monitor-and-route-by-host.md)，会话状态由监控层提供。[`HostResolver`](../Sources/AgentDeckRuntime/HostResolver.swift) 只为声明了 `processHost` 的工具查找宿主。DSH 两端都标记为只读，跳过 T3 线程匹配、进程祖先和工作目录推断。即使原生 ID 或目录相同，也不会跳到另一个 T3 线程或启动服务的终端。

[`DeckStore`](../Sources/AgentDeckRuntime/DeckStore.swift) 通过宿主解析接口接收访问时间，T3 仍提供原有的线程跳转、已读同步、项目发现和发指令功能。DSH 不使用这些接口。[DSH 客户端内的 `openSession`](https://github.com/deepseek-ai/deepseek-harness/blob/dsh-v0.3.0-rc.4/packages/client/ui-workspace/README.md#L94) 和[桌面端唤起窗口的 `dsh://open`](https://github.com/deepseek-ai/deepseek-harness/blob/dsh-v0.3.0-rc.4/apps/desktop/README.md) 都不足以保证从 Deck 直达指定会话，因此未提供该按钮。

## 核对插件行为

[只读插件](../Vendor/agent-monitor/src/adapters/dsh.js)通过 [Cordis](https://github.com/deepseek-ai/deepseek-harness/blob/dsh-v0.3.0-rc.4/docs/architecture.md#events) 订阅 Agent 和回合事件。只传标识、目录、状态、时间和父子关系，不转发对话、工具参数、答案或错误原文。

- 插件根据 `profileContext.name` 区分客户端。Web 沿用 `dsh:<session.id>`，Desktop 使用 `dsh-desktop:<session.id>`。两端原生 ID 相同时，提醒和父子关系仍各自独立。只有明确标记为 `subagent` 的子会话才按 `parentSession` 归入父会话。
- 普通分支独立显示。旧版保留来源 ID 时用 `forked_from` 标明来源，新版只有 `isSeeded` 时标为「分支」。继承的历史和补写的结束事件不产生待验收提醒。
- 若宿主提供 `sessionStatus.follow`，插件只订阅已读状态。当前会话的 `readTurn`、`completedTurn` 和插件记录的成功完成轮次一致，且没有手动未读标记时，AgentDeck 清除此轮提醒。AgentDeck 的本地已读操作不会写回 DSH。
- 每 250 毫秒读取[网关待处理事件](https://github.com/deepseek-ai/deepseek-harness/blob/dsh-v0.3.0-rc.4/packages/api/gateway/README.md#L37)。同类请求全部处理完才解除提醒。网关临时不可用时保留上一次状态。两次采样之间已结束的请求可能不会显示，处理结果以 DSH 为准。
- 按[回合结束原因](https://github.com/deepseek-ai/deepseek-harness/blob/dsh-v0.3.0-rc.4/packages/core/session/src/types.ts#L201-L233)区分完成、中止和失败。回合结束后保留在线会话，实例释放后才移出看板。
- 监控进程重启后，插件重连并发送内存中的活跃快照。DSH 服务重启后，只能按当前 Agent 和待处理请求恢复观测，无法补报停机期间结束的回合。

## 复查验证范围

在隔离目录用设置页调用的接口预览、接入、重复接入和移除。使用构建产物中的插件和监控进程，直接启动 DSH Web `0.2.3-alpha.2`，没有传入 `--patch`。卸载后原配置逐字恢复，原有插件仍会加载。测试插件创建真实会话并注入回合边界，调用 DSH 的审批和提问接口后超时取消。将生成的快照送入禁用 T3 的 `DeckStore`，观察到工作、等待审批、恢复、等待提问、恢复、待验收和退出移除。分别在等待审批和完成后重启监控进程，审批状态和原始时间均恢复，已读结果没有再次提醒。

[Swift 测试](../Tests/AgentDeckTests/DynamicHarnessTests.swift)覆盖未登记工具、筛选、与 T3 同 ID 的会话及启动路径转义。[内置监控测试](../Tests/AgentMonitorTests/monitor.test.mjs)覆盖关闭扫描时的插件上报。独立仓库的 `test/dsh.test.js` 覆盖重连、并发请求和子代理。

在隔离环境中同时启动 Web 与 Desktop Host，测试进程模拟 Electron 主进程与 Host 的通信。两端使用相同目录和原生会话 ID，Web 等待审批、Desktop 等待回答时，同一份快照中有两条独立提醒。分别卸载后，两份原配置均逐字恢复。

### 从客户端验证接入和移除

在 macOS 上使用 DSH `0.2.3-alpha.2` 本地构建、隔离的工作区和真实模型完成以下检查。

1. 在 AgentDeck 设置里接入 Web，确认 Desktop 的配置不变。启动 Web 和 Electron 桌面端，均不加 `--patch`。
2. 在 Desktop 中让模型调用提问工具，暂不回答。在 Web 中选择「仅可查看」，让模型申请在临时项目中新建文件。确认 AgentDeck 显示两条待处理会话，审批前文件不存在。
3. 在 Desktop 回答问题并在 Deck 点选完成的会话，确认 Web 的审批仍保留。在 Web 选择「允许一次」，核对新文件内容，再在 Deck 验收 Web 结果。
4. 退出客户端后逐端移除、重新接入。DSH 保存设置时可能会把长路径折成多行，或把插件标记移到文末。核对两端配置都可识别，已有偏好和另一端的配置均保留。
5. 重启两端，确认会话恢复且没有重复提醒。单独退出 Desktop 后，Web 会话仍在线。

测试时通过桌面端登记共享工作区，重启 Web 后使用该目录。Web 首轮使用旧模型配置时，DSH 报告不支持推理等级 `max`，Deck 显示「异常」。在测试会话中改用 DeepSeek-V4.1-Flash 和 High 后完成审批。未覆盖 Web 原生目录选择器、正式打包的桌面客户端或物理键盘。
