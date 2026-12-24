import SwiftUI
import UIKit

struct ScriptRoute: Hashable {
    let script: TermScript
    let host: SshHost
    let autostart: Bool
}

// MARK: - 脚本页：每个脚本各自选 VPS，点大图标就跑，点小仓鼠看结果
struct ScriptsPage: View {
    /// 打开运行/结果页。
    let open: (ScriptRoute) -> Void
    /// 还没有服务器时去添加。
    let addHost: () -> Void
    /// 顶部小终端里说一句。
    let say: (String, String) -> Void

    @ObservedObject private var hosts = SshHostStore.shared
    @ObservedObject private var store = ScriptStore.shared
    private let look = TermLook.shared
    @State private var picking: TermScript?
    @State private var editing: CustomScript?
    @State private var stageID: String?

    var body: some View {
        VStack(spacing: 12) {
            switch look.layout {
            case .grid: grid
            case .stage: stage
            case .list: list
            }
            Button {
                editing = CustomScript(name: "", command: "", icon: CustomScriptForm.icons[0])
            } label: {
                Text("＋ 添加自己的脚本").font(.body)
                    .foregroundStyle(TermTheme.accent)
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .overlay(RoundedRectangle(cornerRadius: 20)
                        .strokeBorder(TermTheme.line,
                                      style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
        }
        .sheet(item: $picking) { script in
            HostPicker(script: script) { host in
                store.choose(host, for: script)
                say("use \(host.displayName)", "\(script.name) 以后在这台上跑")
            }
        }
        .sheet(item: $editing) { script in
            CustomScriptForm(script: script,
                             isNew: !store.customs.contains { $0.id == script.id }) {
                say("保存 \($0.name)", "点大图标就能跑")
            }
        }
    }

    private func actions(_ script: TermScript) -> ScriptCardActions {
        ScriptCardActions(
            run: { go(script, autostart: !script.needsChoice) },
            result: { go(script, autostart: false) },
            pick: { if hosts.hosts.isEmpty { addHost() } else { picking = script } },
            edit: { if case .custom(let custom) = script { editing = custom } })
    }
    private func go(_ script: TermScript, autostart: Bool) {
        guard let host = store.host(for: script, in: hosts.hosts) else {
            say(script.name, "先添加一台服务器才能跑")
            addHost()
            return
        }
        if autostart { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
        open(ScriptRoute(script: script, host: host, autostart: autostart))
    }
    private func info(_ script: TermScript) -> ScriptCardInfo {
        let host = store.host(for: script, in: hosts.hosts)
        return ScriptCardInfo(script: script, hostName: host?.displayName ?? "先添加服务器",
                              status: host.flatMap { store.status(script, on: $0) })
    }

    // MARK: 宫格

    private var grid: some View {
        let scripts = store.scripts
        return VStack(spacing: 12) {
            ForEach(Array(stride(from: 0, to: scripts.count, by: 2)), id: \.self) { i in
                HStack(spacing: 12) {
                    ForEach(scripts[i..<min(i + 2, scripts.count)]) { script in
                        ScriptGridCard(info: info(script), actions: actions(script))
                    }
                }
            }
        }
    }

    // MARK: 舞台

    private var stage: some View {
        let scripts = store.scripts
        let current = stageID ?? scripts.first?.id
        return VStack(spacing: 12) {
            ScrollView(.horizontal) {
                HStack(spacing: 12) {
                    ForEach(scripts) { script in
                        ScriptStageCard(info: info(script), actions: actions(script))
                            .containerRelativeFrame(.horizontal)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $stageID)
            .contentMargins(.horizontal, 32, for: .scrollContent)
            .frame(height: 404)
            .padding(.horizontal, -14)

            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(scripts) { script in
                        let selected = script.id == current
                        Button {
                            withAnimation(.snappy) { stageID = script.id }
                        } label: {
                            HamImage(name: script.icon, width: 40, height: 34)
                                .opacity(selected ? 1 : 0.55)
                                .frame(width: 48, height: 48)
                                .background(selected ? TermTheme.selected : .clear,
                                            in: RoundedRectangle(cornerRadius: 16))
                        }
                        .buttonStyle(PressStyle())
                        .accessibilityLabel(script.name)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        }
    }

    // MARK: 清单

    private var list: some View {
        VStack(alignment: .leading, spacing: 7) {
            group("体检", [.tool(.tq), .tool(.ecs), .tool(.ipq), .tool(.nq)])
            group("部署和调优", [.tool(.cf), .tool(.tune)])
            if !store.customs.isEmpty {
                group("我的脚本", store.customs.map(TermScript.custom))
            }
        }
    }
    private func group(_ title: String, _ scripts: [TermScript]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.subheadline).foregroundStyle(TermTheme.sub)
                .padding(.leading, 4)
            VStack(spacing: 0) {
                ForEach(scripts) { script in
                    ScriptRow(info: info(script), actions: actions(script))
                    if script != scripts.last {
                        Rectangle().fill(TermTheme.line).frame(height: 1)
                            .padding(.leading, 98)
                    }
                }
            }
            .termCard()
        }
        .padding(.bottom, 8)
    }
}

// MARK: - 三种卡片

struct ScriptCardInfo {
    let script: TermScript
    let hostName: String
    let status: ScriptStatus?
    var hue: Color { Color(hex: script.hue) }
    var isCustom: Bool {
        if case .custom = script { return true }
        return false
    }
}

struct ScriptCardActions {
    let run, result, pick, edit: () -> Void
}

private struct ScriptGridCard: View {
    let info: ScriptCardInfo
    let actions: ScriptCardActions
    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                RunButton(info: info, action: actions.run) {
                    VStack(spacing: 0) {
                        ScriptPicture(info: info, width: 112, height: 92, shadow: 92)
                            .frame(height: 112, alignment: .bottom)
                            .padding(.bottom, 9)
                        ScriptName(info: info, font: .headline)
                        Text(info.script.duration.map { "\(info.script.purpose) · \($0)" }
                             ?? info.script.purpose)
                            .font(.footnote).foregroundStyle(TermTheme.sub)
                            .lineLimit(1).minimumScaleFactor(0.75)
                    }
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, minHeight: 174, alignment: .top)
                }
                HStack(alignment: .top, spacing: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        if info.status != nil {
                            StatusText(status: info.status).padding(.top, 14)
                                .allowsHitTesting(false)
                        }
                        if info.isCustom { EditButton(action: actions.edit) }
                    }
                    .padding(.leading, 13)
                    Spacer()
                    PlayBadge(hue: info.hue, size: 28).padding(11).allowsHitTesting(false)
                }
                ResultButton(info: info, size: 38, action: actions.result)
                    .offset(x: 44, y: 72)
            }
            HostButton(info: info, action: actions.pick)
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(TermTheme.strip)
        }
        .frame(maxWidth: .infinity)
        .background(ScriptGlow(hue: info.hue, strength: 0.34))
        .clipShape(RoundedRectangle(cornerRadius: 26))
        .overlay(RoundedRectangle(cornerRadius: 26)
            .strokeBorder(info.hue.opacity(0.4), lineWidth: 1))
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }
}

private struct ScriptStageCard: View {
    let info: ScriptCardInfo
    let actions: ScriptCardActions
    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                RunButton(info: info, action: actions.run) {
                    VStack(spacing: 0) {
                        ScriptPicture(info: info, width: 230, height: 164, shadow: 180)
                            .frame(height: 196, alignment: .bottom)
                            .padding(.bottom, 14)
                        ScriptName(info: info, font: .title.bold())
                        Text(info.script.duration.map { "\(info.script.purpose) · \($0)" }
                             ?? info.script.purpose)
                            .font(.subheadline).foregroundStyle(TermTheme.sub)
                            .lineLimit(1)
                        Label(info.script.needsChoice ? "选方式" : "开跑", systemImage: "play.fill")
                            .font(.body.bold()).foregroundStyle(Color(hex: 0x0A1226))
                            .padding(.horizontal, 24)
                            .frame(height: 44)
                            .background(info.hue, in: Capsule())
                            .padding(.top, 11)
                    }
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: 336, alignment: .top)
                }
                HStack(alignment: .top) {
                    StatusText(status: info.status).padding(.top, 16)
                        .allowsHitTesting(false)
                    Spacer()
                    if info.isCustom { EditButton(action: actions.edit).padding(.top, 2) }
                }
                .padding(.horizontal, 18)
                ResultButton(info: info, size: 60, action: actions.result)
                    .offset(x: 86, y: 138)
            }
            HostButton(info: info, action: actions.pick)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(TermTheme.strip, in: RoundedRectangle(cornerRadius: 20))
                .padding(.horizontal, 14).padding(.bottom, 14)
        }
        .frame(maxWidth: .infinity)
        .background(ScriptGlow(hue: info.hue, strength: 0.46))
        .clipShape(RoundedRectangle(cornerRadius: 32))
        .overlay(RoundedRectangle(cornerRadius: 32)
            .strokeBorder(info.hue.opacity(0.4), lineWidth: 1))
        .dynamicTypeSize(...DynamicTypeSize.large)
    }
}

private struct ScriptRow: View {
    let info: ScriptCardInfo
    let actions: ScriptCardActions
    var body: some View {
        ZStack(alignment: .topLeading) {
            RunButton(info: info, action: actions.run) {
                HStack(alignment: .top, spacing: 14) {
                    ScriptPicture(info: info, width: 66, height: 56, shadow: 0)
                        .frame(width: 76, height: 70, alignment: .bottom)
                    HStack(alignment: .firstTextBaseline) {
                        ScriptName(info: info, font: .headline)
                        Spacer(minLength: 6)
                        if !info.isCustom, let duration = info.script.duration {
                            Text(duration).font(.footnote).foregroundStyle(TermTheme.sub)
                                .lineLimit(1)
                        }
                    }
                    .padding(.top, 13)
                }
                .padding(.leading, 8).padding(.trailing, info.isCustom ? 60 : 14)
                .frame(maxWidth: .infinity, minHeight: 82, alignment: .topLeading)
            }
            PlayBadge(hue: info.hue, size: 20).offset(x: 8, y: 8).allowsHitTesting(false)
            VStack(spacing: 0) {
                Spacer()
                HStack {
                    HostButton(info: info, action: actions.pick).frame(height: 42)
                    Spacer()
                    StatusText(status: info.status).allowsHitTesting(false)
                }
                .padding(.leading, 90).padding(.trailing, 14)
            }
            .frame(height: 82)
            ResultButton(info: info, size: 34, action: actions.result)
                .offset(x: 48, y: 34)
            if info.isCustom {
                EditButton(action: actions.edit)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 14)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }
}

// MARK: - 卡片零件

private struct RunButton<Label: View>: View {
    let info: ScriptCardInfo
    let action: () -> Void
    @ViewBuilder let label: Label
    var body: some View {
        Button(action: action) { label.contentShape(Rectangle()) }
            .buttonStyle(PressStyle(scale: 0.96))
            .accessibilityLabel(info.status == .running
                                ? "查看 \(info.script.name) 的进度"
                                : info.script.needsChoice ? "打开 \(info.script.name)"
                                : "运行 \(info.script.name)")
            .accessibilityHint("在 \(info.hostName) 上")
    }
}

private struct ScriptPicture: View {
    let info: ScriptCardInfo
    let width, height, shadow: CGFloat
    var body: some View {
        ZStack(alignment: .bottom) {
            if shadow > 0 {
                Ellipse().fill(.black.opacity(0.17))
                    .frame(width: shadow, height: shadow * 0.14)
                    .offset(y: shadow * 0.05)
            }
            HamImage(name: info.script.icon, width: width, height: height)
                .bouncing(info.status == .running)
        }
    }
}

private struct ScriptName: View {
    let info: ScriptCardInfo
    let font: Font
    var body: some View {
        Text(info.script.name).font(font).foregroundStyle(TermTheme.text)
            .lineLimit(1).minimumScaleFactor(0.7)
    }
}

private struct ScriptGlow: View {
    let hue: Color
    let strength: Double
    var body: some View {
        ZStack {
            LinearGradient(colors: [TermTheme.cardTop, TermTheme.cardBottom],
                           startPoint: .top, endPoint: .bottom)
            GeometryReader { proxy in
                RadialGradient(colors: [hue.opacity(strength), hue.opacity(0)],
                               center: UnitPoint(x: 0.5, y: 0.2),
                               startRadius: 0, endRadius: proxy.size.height * 0.62)
            }
        }
    }
}

private struct PlayBadge: View {
    let hue: Color
    let size: CGFloat
    var body: some View {
        Image(systemName: "play.fill")
            .font(.system(size: size * 0.42))
            .foregroundStyle(Color(hex: 0x0A1226))
            .offset(x: size * 0.04)
            .frame(width: size, height: size)
            .background(hue, in: Circle())
            .accessibilityHidden(true)
    }
}

private struct StatusText: View {
    let status: ScriptStatus?
    var body: some View {
        Text(status?.title ?? "还没跑过").font(.footnote).foregroundStyle(color)
    }
    private var color: Color {
        switch status {
        case .running: return TermTheme.running
        case .done: return TermTheme.ok
        case .failed: return TermTheme.danger
        case .stopped: return TermTheme.warn
        case nil: return TermTheme.sub
        }
    }
}

private struct EditButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text("编辑").font(.footnote).foregroundStyle(TermTheme.accent)
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct HostButton: View {
    let info: ScriptCardInfo
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(info.hostName).font(.subheadline.weight(.medium))
                    .foregroundStyle(TermTheme.text)
                    .lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2.bold())
                    .foregroundStyle(TermTheme.accent)
            }
            .padding(.horizontal, 8)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(info.script.name) 在 \(info.hostName) 上跑")
        .accessibilityHint("换一台")
    }
}

/// 看结果的小仓鼠：运行中转圈，有结果亮绿环。点击区比图大一圈。
private struct ResultButton: View {
    let info: ScriptCardInfo
    let size: CGFloat
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HamImage(name: "ico-del", width: size, height: size)
                .background(TermTheme.selected, in: Circle())
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(TermTheme.sheet, lineWidth: 2))
                .overlay {
                    switch info.status {
                    case .running: SpinRing().padding(-3)
                    case .done: Circle().strokeBorder(Color(hex: 0x34D399), lineWidth: 2.5).padding(-2)
                    default: Circle().strokeBorder(TermTheme.line, lineWidth: 1)
                    }
                }
                .padding(max(6, (48 - size) / 2))
                .contentShape(Circle())
        }
        .buttonStyle(PressStyle(scale: 0.88))
        .accessibilityLabel("查看 \(info.script.name) 在 \(info.hostName) 上的结果")
    }
}

private struct SpinRing: View {
    @State private var spinning = false
    var body: some View {
        Circle().trim(from: 0, to: 0.4)
            .stroke(TermTheme.running, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            .rotationEffect(.degrees(spinning ? 360 : 0))
            .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: spinning)
            .onAppear { spinning = true }
    }
}

// MARK: - 选 VPS

private struct HostPicker: View {
    let script: TermScript
    let choose: (SshHost) -> Void
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var hosts = SshHostStore.shared
    @ObservedObject private var store = ScriptStore.shared

    var body: some View {
        let current = store.host(for: script, in: hosts.hosts)?.id
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(script.name) 在哪台上跑").font(.title3.bold())
                    .foregroundStyle(TermTheme.text)
                    .padding(.horizontal, 6).padding(.bottom, 8)
                ForEach(hosts.hosts) { host in
                    let selected = host.id == current
                    Button {
                        choose(host)
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            HamImage(name: "ham-f0", width: 38)
                            Text(host.displayName).font(.body.weight(.medium))
                                .foregroundStyle(TermTheme.text)
                            Spacer()
                            if let status = store.status(script, on: host) {
                                StatusText(status: status)
                            }
                        }
                        .padding(.horizontal, 12)
                        .frame(minHeight: 60)
                        .background(selected ? TermTheme.selected : .clear,
                                    in: RoundedRectangle(cornerRadius: 18))
                        .overlay(RoundedRectangle(cornerRadius: 18)
                            .strokeBorder(selected ? TermTheme.accent : .clear, lineWidth: 1.5))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle(scale: 0.98))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(14).padding(.top, 12)
        }
        .background(TermTheme.sheet.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - 添加/编辑自己的脚本

struct CustomScriptForm: View {
    static let icons = ["ico-tune", "ico-edit", "ico-add", "ico-tq", "ico-fuse", "ico-nq"]
    private static let maxCommand = 20_000

    @State var script: CustomScript
    let isNew: Bool
    let saved: (CustomScript) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var problem = ""
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    label("名字")
                    TextField("", text: $script.name,
                              prompt: Text("例如：重启 Docker").foregroundStyle(TermTheme.sub))
                        .termField()
                    label("命令（可以多行，用 bash 跑）")
                    CodeEditor(text: $script.command)
                        .frame(height: 150)
                        .padding(4)
                        .background(TermTheme.control, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(TermTheme.line, lineWidth: 1))
                    Text("点大图标会直接跑，不再确认。跑的时候没法输入，需要回答的命令请加 -y 之类的参数。")
                        .font(.footnote).foregroundStyle(TermTheme.sub)
                    label("图标")
                    HStack(spacing: 6) {
                        ForEach(Self.icons, id: \.self) { icon in
                            let selected = icon == script.icon
                            Button { script.icon = icon } label: {
                                HamImage(name: icon, width: 42, height: 38)
                                    .frame(maxWidth: .infinity, minHeight: 52)
                                    .background(selected ? TermTheme.selected : TermTheme.control,
                                                in: RoundedRectangle(cornerRadius: 14))
                                    .overlay(RoundedRectangle(cornerRadius: 14)
                                        .strokeBorder(selected ? TermTheme.accent : .clear,
                                                      lineWidth: 1.5))
                            }
                            .buttonStyle(PressStyle())
                            .accessibilityLabel("图标 \((Self.icons.firstIndex(of: icon) ?? 0) + 1)")
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                    if !problem.isEmpty {
                        Text(problem).font(.subheadline).foregroundStyle(TermTheme.danger)
                    }
                    if !isNew {
                        MiniButton(title: "删除这个脚本", danger: true) { confirmDelete = true }
                            .padding(.top, 16)
                    }
                }
                .padding(18)
            }
            .background(TermTheme.sheet.ignoresSafeArea())
            .navigationTitle(isNew ? "添加脚本" : "编辑脚本")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save).bold()
                }
            }
            .alert("删除“\(script.name)”？", isPresented: $confirmDelete) {
                Button("删除", role: .destructive) {
                    ScriptStore.shared.delete(script)
                    dismiss()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("只删琳终端里的这个脚本。如果正在服务器上跑，会继续跑完。")
            }
        }
        .tint(TermTheme.accent)
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.subheadline).foregroundStyle(TermTheme.sub).padding(.top, 8)
    }

    private func save() {
        script.name = String(script.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(16))
        let command = script.command.trimmingCharacters(in: .whitespacesAndNewlines)
        if script.name.isEmpty { problem = "还没填名字"; return }
        if command.isEmpty { problem = "还没填命令"; return }
        if command.utf8.count > Self.maxCommand {
            problem = "命令太长了，最多约两万字。可以放到服务器上，这里只写运行它的那行。"
            return
        }
        ScriptStore.shared.save(script)
        saved(script)
        dismiss()
    }
}

/// 写命令用的输入框：关掉智能引号和破折号，否则 " 会被换成 “，命令就坏了。
private struct CodeEditor: UIViewRepresentable {
    @Binding var text: String
    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        view.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.autocorrectionType = .no
        view.autocapitalizationType = .none
        view.spellCheckingType = .no
        view.accessibilityLabel = "命令"
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) {
        if view.text != text { view.text = text }
        view.textColor = UIColor(TermTheme.text)
    }
    final class Coordinator: NSObject, UITextViewDelegate {
        @Binding var text: String
        init(text: Binding<String>) { _text = text }
        func textViewDidChange(_ view: UITextView) { text = view.text }
    }
}
