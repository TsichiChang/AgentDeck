import SwiftUI

struct DashboardView: View {
    @ObservedObject var store: DeckStore
    @ObservedObject var ui: DeckViewState
    let editCommands: () -> Void
    private var prompt: String { ui.prompt }
    private var newMode: Bool { get { ui.newMode } nonmutating set { ui.newMode = newValue } }
    private var newProject: UUID? { get { ui.newProject } nonmutating set { ui.newProject = newValue } }
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Picker("项目", selection: $store.filter) {
                            Text("全部项目").tag(UUID?.none)
                            ForEach(store.preferences.projects) { p in Text(p.name).tag(Optional(p.id)) }
                        }.frame(maxWidth: 260)
                        Spacer()
                        Button { store.prioritize() } label: { Label("优先排序", systemImage: "arrow.up.arrow.down") }.help("固定会话优先，其次等待处理和运行中的会话")
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("SUPERDOCK").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Spacer()
                            Text("\(store.visible.count) 个会话 · 第 \(store.page + 1)/\(store.pageCount) 页").font(.caption).foregroundStyle(.secondary)
                        }
                        RoundedRectangle(cornerRadius: 5).fill(Color(deckHex: store.frame.ambient ?? "30343B")).frame(height: 10)
                            .accessibilityLabel("虚拟氛围灯")
                        LazyVGrid(columns: columns, spacing: 10) {
                            ForEach(0..<SessionBoard.size, id: \.self) { index in slotCard(index) }
                        }
                        HStack {
                            Button { store.input(.previousPage) } label: { Image(systemName: "chevron.left") }.disabled(store.page == 0)
                            Spacer(); Text("⌘ 1–6  ·  选择会话").font(.caption).foregroundStyle(.secondary); Spacer()
                            Button { store.input(.nextPage) } label: { Image(systemName: "chevron.right") }.disabled(store.page + 1 >= store.pageCount)
                        }
                    }.padding(12).background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 14))
                    HStack { Text("命令键").font(.headline); Spacer(); Button("编辑", action: editCommands).buttonStyle(.link) }
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(Array(store.preferences.commands.enumerated()), id: \.element.id) { index, command in
                            Button { store.input(.command(index)) } label: {
                                HStack { Text("C\(index+1)").font(.caption.monospaced()).foregroundStyle(.secondary); Spacer(); Text(command.title).lineLimit(1); Spacer() }.padding(8)
                            }.buttonStyle(.bordered).disabled(store.selection == nil || store.selection?.stale == true || store.isSending).help(command.prompt)
                        }
                    }
                    if store.sessions.isEmpty && !store.isRefreshing {
                        ContentUnavailableView("没有会话", systemImage: "rectangle.stack.badge.plus", description: Text("在设置中添加已有 T3 项目，或刷新会话。"))
                    }
                }.padding(16)
            }
            Divider()
            ScrollView { detail.padding(16) }.frame(width: 306)
        }
    }
    private func slotCard(_ index: Int) -> some View {
        let session = store.slots[index], light = Color(deckHex: store.frame.slots[index].color)
        let selected = session != nil && session?.id == store.selectedID
        return Button { newMode = false; store.input(.slot(index)) } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("A\(index+1)").font(.caption.monospaced().weight(.semibold))
                    Spacer()
                    if let session, store.preferences.favorites.contains(session.id) { Image(systemName: "pin.fill").font(.caption) }
                    Circle().fill(light).frame(width: 9, height: 9)
                }.foregroundStyle(.secondary)
                Text(session?.thread.title ?? "未分配").font(.callout.weight(.semibold)).lineLimit(2).frame(height: 34, alignment: .topLeading)
                Text(session?.project.name ?? "—").font(.caption).lineLimit(1).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(session?.stale == true ? "连接失效" : (session?.state.title ?? "未分配")).font(.caption.weight(.medium)).foregroundStyle(light)
                RoundedRectangle(cornerRadius: 3).fill(light).frame(height: 4)
            }.padding(10).frame(maxWidth: .infinity, minHeight: 120, alignment: .leading)
                .background(light.opacity(session == nil ? 0.04 : 0.11), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? Color.accentColor : light.opacity(0.35), lineWidth: selected ? 2 : 1))
        }.buttonStyle(.plain).disabled(session == nil).keyboardShortcut(KeyEquivalent(Character(String(index+1))), modifiers: .command)
            .accessibilityLabel("槽位 \(index+1)：\(session?.thread.title ?? "未分配")")
    }
    private var detail: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack { Text(newMode ? "新建会话" : "选中的会话").font(.headline); Spacer(); Button(newMode ? "返回" : "新建") { newMode.toggle(); newProject = store.selection?.project.id ?? store.filter ?? store.preferences.projects.first?.id } }
            if newMode {
                Picker("目标项目", selection: $ui.newProject) {
                    Text("选择项目").tag(UUID?.none)
                    ForEach(store.preferences.projects) { p in Text(p.name).tag(Optional(p.id)) }
                }
            } else if let session = store.selection {
                Text(session.thread.title).font(.title3.weight(.semibold)).textSelection(.enabled)
                Text(session.project.name).font(.callout).foregroundStyle(.secondary)
                LabeledContent("状态", value: session.stale ? "数据已过期" : session.state.title)
                LabeledContent("模型", value: session.thread.model ?? "—")
                LabeledContent("请求数", value: session.thread.pendingRequestCount.map(String.init) ?? "未查询")
                if let updated = session.thread.updatedAt { Text("更新：\(updated)").font(.caption2).foregroundStyle(.secondary) }
                HStack {
                    Button { store.openSelection() } label: { Label("打开 T3", systemImage: "arrow.up.right.square") }.buttonStyle(.borderedProminent)
                    Button { store.toggleFavorite(session) } label: { Image(systemName: store.preferences.favorites.contains(session.id) ? "pin.fill" : "pin") }.help("固定到收藏；下次优先排序时置顶")
                }
                if session.state == .waiting { Text("请在 T3 的原始会话中核对并处理请求。AgentDeck 不会自动批准。 ").font(.caption).foregroundStyle(.orange) }
            } else { Text("点击一个 A 槽位选择会话。").foregroundStyle(.secondary) }
            Divider()
            Text(newMode ? "初始指令" : "自定义指令").font(.headline)
            TextEditor(text: $ui.prompt).font(.body).scrollContentBackground(.hidden).padding(6).frame(minHeight: 115).background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
            Button {
                if newMode, let project = store.preferences.projects.first(where: { $0.id == newProject }) { store.prepareNew(project: project, prompt: prompt) }
                else if !newMode { store.prepareSend(prompt) }
            } label: { Label(newMode ? "创建会话…" : "发送指令…", systemImage: "paperplane") }.buttonStyle(.borderedProminent)
                .disabled(store.isSending || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (newMode ? !store.preferences.projects.contains(where: { $0.id == newProject }) : store.selection == nil || store.selection?.stale == true))
            Text("发送前需确认目标和内容。运行中的会话会在 T3 中排队处理消息。 ").font(.caption).foregroundStyle(.secondary)
            Divider()
            Text("中断任务、审批权限、模型切换：当前 T3 CLI 没有对应公开操作。请通过“打开 T3”完成。 ").font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
