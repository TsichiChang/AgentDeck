# AgentDeck

跨 **Harness** 的本机 Agent 会话状态投射与宿主调度台，负责将观测到的 **Session** 状态同步至各类 **Display Surface**，并通过 **Attention Queue**、**Anchor** 与宿主捷径将触发路由回对应的 **Host**。

## Language

### Observation & Routing

**Harness**:
被观测与调度的 AI Coding Agent 工具或运行形态，其会话生命周期、推理执行与权限确认由原工具自身维护。
_Avoid_: backend, provider, agent CLI, engine

**Host**:
承载某个 **Session** 并供人类直接查看、输入与审批的前台交互容器（如聚合工作台、终端模拟器或原生桌面客户端），与底层 **Harness** 正交。
_Avoid_: runtime, client, shell, container, wrapper

**Session**:
代表一次独立交互任务或多智能体协作组的顶层 Agent 会话单元，运行于特定 **Harness** 并栖身于某个 **Host**，是呈现状态与执行跳转的核心对象。
_Avoid_: thread, conversation, process, run

**Host Action**:
由特定 **Host** 对外开放的可选会话控制动作（如新建 **Session** 或投递预设消息）；不支持外部控制的 **Host** 仅提供状态展示与界面跳转。
_Avoid_: write command, macro, mutation, CLI command

### Navigation & Presentation

**Attention Queue**:
按人工介入紧迫度自动汇聚待处理 **Session**（等待输入、未查看异常或待验收完成）的有序队列，供用户通过自定义绑定的单一触发键依次跳转消纳。
_Avoid_: notification list, alert stack, backlog, unread tab

**Anchor**:
由用户主动定义并固定指向特定工作区（或钉住特定 **Session**）的空间捷径，键位关系恒定、不随会话启停或翻页而漂移。
_Avoid_: dynamic slot, paged slot, tab index, channel

**Display Surface**:
接收状态快照并呈现视觉反馈的物理硬件（如键盘环境灯箱、按键矩阵、外接状态屏）或桌面浮窗界面，各自按物理形态展示宏观最高优态势或会话明细。
_Avoid_: output device, renderer, LED driver, monitor
