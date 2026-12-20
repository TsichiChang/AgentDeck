# 一体化集成 Agent Monitor 状态观测，并按 Host 路由公开 CLI 跳转与 T3 专属快捷键

我们将 AgentDeck 重定位为跨 **Harness** 的一体化状态投射与宿主路由中枢：底层所有 **Session** 运行状态统一由内置集成的 `agent-monitor` 单一真相源驱动（开箱一体化打包与生命周期托管，不要求用户单独安装外部观测工具），AgentDeck 上层不再维护第二套轮询状态机；交互侧解耦 **Harness**（Agent 内核）与 **Host**（会话栖身的交互容器），按具体 **Session** 跳转时优先采用目标 **Host** 的公开 CLI（及官方 URL Scheme），同时在接入 T3 时继续保留将自定义全局按键映射至 T3 原生 `⌘ + 数字`（`thread.jump.1…9`）侧边栏快切的能力。

## Considered Options

- **让用户单独安装配置外部 `agent-monitor` CLI 再由 AgentDeck 查找路径接入**：放弃。拆分为两个需分别维护的本机工具会割裂开箱体验；采用一体化内置集成，由 AgentDeck 直接内聚观测运行时与四端一键接入引导。
- **在 `agent-monitor` 观测模型内耦合 T3 专属概念**：放弃。观测核心保持跨 **Harness**（`claude` / `codex` / `agy` / `pi`）中立；T3 `threadId` 与原生 `session_id` 的只读身份关联（读取 T3 本地 `statev2.sqlite` 的 `provider_threads`）严格收敛在 T3 **Host** 适配器内，仅用于跳转与 **Host Action**，绝不覆写规范六态。
- **用 AppleScript 或 UI 元素遍历脚本强行支持无公开 CLI 的终端**：放弃。对暂未暴露公开焦点切换 CLI 的终端（如原生 `Terminal.app`、`iTerm2`、独立 `Ghostty`）先行推迟切 Tab 实现，不引入脆弱的终端脚本钩子。
- **完全砍掉 T3 的 `⌘ + 数字` 侧边栏快切映射**：放弃。T3 原生内建了 `⌘1…⌘9`（`thread.jump.1…9`）侧边栏位置快切，保留「全局拉起 T3 并转发对应 `⌘ + 数字`」作为可选按键绑定动作，能让习惯按 T3 侧边栏位置切会话的用户在不处于 T3 前台时也能一键直达。
- **向终端 TTY / `tmux send-keys` 盲注文本以在非 T3 环境强造写能力**：放弃。未知 TUI 焦点或审批弹窗下盲注按键存在高危误操作风险；写与新建收敛为可选 **Host Action**，仅对提供安全公开命令的 **Host** 开放。

## Consequences

- **首期 Host 跳转支持矩阵**：
  - **T3 Code**：同时支持「按具体 **Session** 的官方线程深链精确直达（用于 **Attention Queue**、**Anchor** 与速切浮窗）」与「用户可选绑定的 T3 `⌘1…⌘9` 侧边栏序号直达」，空工作区新建走 `t3 app <workspace>`；
  - **Codex Desktop**：通过公开 CLI `codex app <workspace>` 及 `codex://` Scheme 跳转或打开草稿；
  - **具备公开控制 CLI 的终端/复用器与编辑器**：`tmux`（`tmux select-window` / `select-pane`）、`cmux`（`cmux select-workspace` / `focus-pane`）、`WezTerm`（`wezterm cli activate-pane`）、`kitty`（`kitten @ focus-window`），以及 `VS Code` / `Cursor` / `Zed`（各自公开 CLI 按工作区聚焦）；
  - **暂缓切 Tab 实现**：无公开切 Tab CLI 的终端仅展示实时状态，待上游提供公开 CLI 后再接入。
- **可选 Host Action 边界**：现阶段对 T3 **Host** 基于 `t3` CLI 开放新建会话（`t3 app` 免确认直达、`t3 thread start` 预设启动）与消息投递（`t3 thread send`）；其余纯观测 **Host** 自动隐藏不可用的写入口。
