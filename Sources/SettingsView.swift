import SwiftUI
import AppKit

struct CommandsView: View {
    @ObservedObject var store: DeckStore
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("自定义命令键").font(.title2.bold())
                Text("每个命令都将在选中的 T3 会话中发送；按键只准备草稿，必须经过确认。 ").foregroundStyle(.secondary)
                ForEach(Array(store.preferences.commands.enumerated()), id: \.element.id) { i, command in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("C\(i+1)").font(.headline.monospaced()).foregroundStyle(.secondary)
                            TextField("命令名称", text: Binding(get: { store.preferences.commands.first(where: { $0.id == command.id })?.title ?? command.title }, set: { value in store.edit(.commandTitle(command.id, value)) }))
                        }
                        TextEditor(text: Binding(get: { store.preferences.commands.first(where: { $0.id == command.id })?.prompt ?? command.prompt }, set: { value in store.edit(.commandPrompt(command.id, value)) }))
                            .font(.body).frame(height: 64).padding(4).background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
                    }.padding(12).background(.quaternary.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
                }
                Button("恢复默认命令") { store.edit(.resetCommands) }
            }.padding(20)
        }
    }
 }

struct SettingsView: View {
    @ObservedObject var store: DeckStore
    @ObservedObject var ui: DeckViewState
    private var projectPath: String { get { ui.projectPath } nonmutating set { ui.projectPath = newValue } }
    private var profileName: String { get { ui.profileName } nonmutating set { ui.profileName = newValue } }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                GroupBox("T3 项目") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("添加已经在 T3 中存在的项目目录。AgentDeck 只读取这些项目，不修改 T3 项目注册。 ").font(.caption).foregroundStyle(.secondary)
                        ForEach(store.preferences.projects) { project in
                            HStack { VStack(alignment: .leading) { Text(project.name).fontWeight(.medium); Text(project.path).font(.caption).foregroundStyle(.secondary).lineLimit(1) }; Spacer(); Button { store.removeProject(project.id) } label: { Image(systemName: "minus.circle") }.help("仅从 AgentDeck 移除") }
                        }
                        HStack {
                            TextField("已有项目的本地路径", text: $ui.projectPath)
                            Button("添加") { if store.addProject(projectPath) { projectPath = "" } }.disabled(projectPath.isEmpty)
                            Button("选择文件夹…") { let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.allowsMultipleSelection = false; if panel.runModal() == .OK, let url = panel.url { store.addProject(url.path) } }
                        }
                    }.padding(6)
                }
                GroupBox("同步与快捷键") {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("刷新间隔", selection: Binding(get: { store.preferences.refreshSeconds }, set: { value in store.edit(.refreshInterval(value)) })) { ForEach(DeckPreferences.refreshIntervals, id: \.self) { interval in Text("\(Int(interval)) 秒").tag(interval) } }.pickerStyle(.segmented)
                        Toggle("启用全局快捷键（⌃⌥⌘）", isOn: Binding(get: { store.preferences.globalHotkeys }, set: { value in store.edit(.hotkeys(value)) }))
                        Text("⌃⌥⌘ + 1–6：选择 Agent；Q W E R T Y U：命令 1–7；[ / ]：翻页；0：刷新；D：打开控制台。支持组合键映射的实体键盘可使用这些快捷键。")
                            .font(.caption).foregroundStyle(.secondary)
                        if let result = store.hotkeyMessage { Text(result).font(.caption).foregroundStyle(.secondary) }
                        Toggle("任务完成、等待处理或失败时通知", isOn: Binding(get: { store.preferences.notifications }, set: { value in store.edit(.notifications(value)) }))
                        Text("命令快捷键仅准备草稿，仍需明确确认发送；不自动审批。快捷键不区分键盘来源。 ").font(.caption).foregroundStyle(.secondary)
                    }.padding(6)
                }
                GroupBox("实体 MADE90 · 原生 Codex 与顶部氛围灯") {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("启用 MADE90 原生键盘接入（0xFF00）", isOn: Binding(get: { store.preferences.nativeKeyboard }, set: { value in store.edit(.nativeKeyboard(value)) }))
                        Toggle("将 ACT06–ACT12 映射到命令 1–7（仅草稿）", isOn: Binding(get: { store.preferences.nativeCommands }, set: { value in store.edit(.nativeCommands(value)) }))
                            .disabled(!store.preferences.nativeKeyboard)
                        Text(store.hardwareMessage).font(.callout)
                        Divider()
                        Toggle("启用顶部 201 颗氛围灯控制（0xFF60）", isOn: Binding(get: { store.preferences.nativeAmbient }, set: { value in store.edit(.nativeAmbient(value)) }))
                        Text(store.ambientMessage).font(.callout)
                        Text("仅接管顶部光幕（ambient 灯区），不影响按键背光与 Codex 六键状态灯；关闭开关、将下方「氛围灯跟随」设为关闭或退出应用时自动恢复键盘原生灯效。")
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(6)
                }
                GroupBox("虚拟 RGB / 氛围灯") {
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("氛围灯跟随", selection: Binding(get: { store.preferences.followSlot }, set: { value in store.edit(.followSlot(value)) })) {
                            Text("关闭").tag(-1)
                            Text("当前选中").tag(SessionBoard.followSelected)
                            ForEach(0..<SessionBoard.size, id: \.self) { i in Text("A\(i+1)").tag(i) }
                        }
                        ForEach(DeckState.allCases, id: \.rawValue) { state in
                            ColorPicker(state.title, selection: Binding(get: { Color(deckHex: store.preferences.colors[state.rawValue] ?? state.hex) }, set: { value in store.edit(.color(state, value.deckHex)) }), supportsOpacity: false)
                        }
                        Button("恢复默认色") { store.edit(.resetColors) }
                    }.padding(6)
                }
                GroupBox("配置档") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("保存当前七个命令、状态灯颜色及氛围灯跟随设置。 ").font(.caption).foregroundStyle(.secondary)
                        HStack { TextField("配置档名称", text: $ui.profileName); Button("保存当前配置") { if store.edit(.saveProfile(profileName)) { profileName = "" } }.disabled(profileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
                        ForEach(store.preferences.profiles) { profile in
                            HStack { Text(profile.name); Spacer(); Button("应用") { store.edit(.applyProfile(profile.id)) }; Button { store.edit(.removeProfile(profile.id)) } label: { Image(systemName: "trash") } }
                        }
                    }.padding(6)
                }
            }.padding(20)
        }
    }
}
