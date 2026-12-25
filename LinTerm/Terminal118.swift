import Foundation
import SwiftUI
import UIKit
import SwiftTerm
import UniformTypeIdentifiers

// MARK: - SSH 终端（1.0.0 起从琳拆为独立 App「琳终端」，功能与 0.10.22 琳内终端一致）
// 服务器卡片点选直连、IP/端口全隐藏只剩 user@***、密码/私钥
// 存 Keychain、插件内生成 ed25519 密钥对、主机指纹校验在认证
// 之前、口令加密迁移备份、一键命令按钮可自定义。渲染 SwiftTerm (MIT)，
// SSH、私钥和迁移包由 Rust 内核（core/）处理，接口见 SshCore.swift。
// 1.1.0 起按梦盒 sshtty v22 源码对齐：
// UI 原文配色布局+仓鼠原图、迁移包 SSHTTY-BACKUP 格式、一键测试/管理。

struct SshHost: Codable, Identifiable, Hashable {
    var id = UUID().uuidString
    var name: String
    var user: String
    var port: Int = 22
    var useKey: Bool = false
    var fingerprint: String = ""   // SHA256:... TOFU 记录
    var hostKeyRecord: String = "" // 完整主机公钥 wire blob base64（梦盒 hostKeys 记录格式）
    var bw: Int = 1000             // 套餐带宽 Mbps（一键调优按它算缓冲）
    var commands: [SshQuickCommand] = SshQuickCommand.defaults
    var masked: String { "\(user)@***" }
    var displayName: String { name.isEmpty ? masked : name }
    var addrKey: String { "ssh.addr.\(id)" }
    var secretKey: String { "ssh.secret.\(id)" }       // 私钥（key 模式）或密码（旧存档）
    var passwordKey: String { "ssh.password.\(id)" }   // 密码（与私钥分开存，梦盒同款双存）
    var keyPassKey: String { "ssh.keypass.\(id)" }

    enum CodingKeys: String, CodingKey {
        case id, name, user, port, useKey, fingerprint, hostKeyRecord, bw, commands
    }
    init(id: String = UUID().uuidString, name: String, user: String, port: Int = 22,
         useKey: Bool = false, fingerprint: String = "", hostKeyRecord: String = "",
         bw: Int = 1000, commands: [SshQuickCommand] = SshQuickCommand.defaults) {
        self.id = id; self.name = name; self.user = user; self.port = port
        self.useKey = useKey; self.fingerprint = fingerprint
        self.hostKeyRecord = hostKeyRecord; self.bw = bw; self.commands = commands
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        user = try c.decodeIfPresent(String.self, forKey: .user) ?? "root"
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? 22
        useKey = try c.decodeIfPresent(Bool.self, forKey: .useKey) ?? false
        fingerprint = try c.decodeIfPresent(String.self, forKey: .fingerprint) ?? ""
        hostKeyRecord = try c.decodeIfPresent(String.self, forKey: .hostKeyRecord) ?? ""
        bw = try c.decodeIfPresent(Int.self, forKey: .bw) ?? 1000
        commands = try c.decodeIfPresent([SshQuickCommand].self, forKey: .commands)
            ?? SshQuickCommand.defaults
    }
}

struct SshQuickCommand: Codable, Identifiable, Hashable {
    var id = UUID().uuidString
    var title: String
    var command: String
    static let defaults: [SshQuickCommand] = [
        .init(title: "体检", command: "uptime; free -h; df -h /; systemctl --failed --no-pager"),
        .init(title: "看日志", command: "journalctl -u emby-gateway -n 50 --no-pager"),
        .init(title: "重启网关", command: "systemctl restart emby-gateway && systemctl status emby-gateway --no-pager"),
        .init(title: "换网关", command: "ls -l /usr/local/bin/emby-gateway*"),
        .init(title: "测速", command: "curl -o /dev/null -s -w '%{speed_download} B/s\\n' https://speed.cloudflare.com/__down?bytes=10000000"),
    ]
}

final class SshHostStore: ObservableObject {
    static let shared = SshHostStore()
    @Published var hosts: [SshHost] = [] {
        didSet { save() }
    }
    /// 存档损坏隔离提示（仿梦盒 v12 自愈：隔离保留、不删，列表页明示）。
    @Published var storeNotice: String?
    private let key = "lin.ssh.hosts"
    init() {
        guard let d = UserDefaults.standard.data(forKey: key) else { return }
        if d.count > 8 * 1024 * 1024 {
            quarantine(d, reason: "存档文件异常过大")
            return
        }
        if let h = try? JSONDecoder().decode([SshHost].self, from: d) {
            var seen = Set<String>()
            hosts = h.filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
        } else {
            quarantine(d, reason: "存档损坏无法解开")
        }
    }
    private func quarantine(_ data: Data, reason: String) {
        // 隔离坏档（改名保留、不删）并从空存档起步，让迁移包导入/重新添加
        // 成为可行的恢复路；隔离写不进去就只提示、不覆盖原档。
        let name = "lin.ssh.hosts.undecryptable-\(Int(Date().timeIntervalSince1970 * 1000))"
        UserDefaults.standard.set(data, forKey: name)
        if UserDefaults.standard.data(forKey: name)?.count == data.count {
            UserDefaults.standard.removeObject(forKey: key)
            storeNotice = "本机旧存档\(reason)，已隔离保留（\(name)）。服务器和私钥请用迁移包导入恢复，或重新添加。"
        } else {
            storeNotice = "存档损坏且隔离失败，已停止加载以保护原数据。"
        }
        hosts = []
    }
    private func save() {
        if let d = try? JSONEncoder().encode(hosts) {
            UserDefaults.standard.set(d, forKey: key)
        }
    }
    func upsert(_ host: SshHost, address: String, secret: String,
                keyPassphrase: String? = nil, password: String? = nil) {
        if !address.isEmpty { Keychain.set(address, for: host.addrKey) }
        if !secret.isEmpty { Keychain.set(secret, for: host.secretKey) }
        if let password, !password.isEmpty {
            Keychain.set(password, for: host.passwordKey)
        }
        if let keyPassphrase {
            if keyPassphrase.isEmpty {
                Keychain.delete(host.keyPassKey)
            } else {
                Keychain.set(keyPassphrase, for: host.keyPassKey)
            }
        }
        if let i = hosts.firstIndex(where: { $0.id == host.id }) {
            hosts[i] = host
        } else {
            hosts.append(host)
        }
    }
    @MainActor
    func mergeImported(_ items: [SshMigration.ImportedHost])
        -> (added: Int, updated: Int, keysReplaced: Int, total: Int) {
        var added = 0
        var updated = 0
        var keysReplaced = 0
        for item in items {
            let endpoint = "\(item.address)|\(item.host.port)|\(item.host.user)"
            let matchIdx = hosts.firstIndex(where: { $0.id == item.host.id })
                ?? hosts.firstIndex(where: {
                    let addr = Keychain.get($0.addrKey) ?? ""
                    return "\(addr)|\($0.port)|\($0.user)" == endpoint
                })
            var h = item.host
            if let idx = matchIdx {
                // 覆盖本机已有条目计数明示（梦盒 v18），不静默回滚新凭据。
                h.id = hosts[idx].id
                if h.commands.isEmpty { h.commands = hosts[idx].commands }
                if !hosts[idx].fingerprint.isEmpty, !h.fingerprint.isEmpty,
                   hosts[idx].fingerprint != h.fingerprint {
                    keysReplaced += 1
                }
                if h.fingerprint.isEmpty {
                    h.fingerprint = hosts[idx].fingerprint
                    h.hostKeyRecord = hosts[idx].hostKeyRecord
                }
                upsert(h, address: item.address, secret: item.secret,
                       keyPassphrase: item.keyPassphrase, password: item.password)
                updated += 1
            } else {
                if h.id.isEmpty || hosts.contains(where: { $0.id == h.id }) {
                    h.id = UUID().uuidString
                }
                upsert(h, address: item.address, secret: item.secret,
                       keyPassphrase: item.keyPassphrase, password: item.password)
                added += 1
            }
        }
        return (added, updated, keysReplaced, hosts.count)
    }
    func delete(_ host: SshHost) {
        Keychain.delete(host.addrKey)
        Keychain.delete(host.secretKey)
        Keychain.delete(host.passwordKey)
        Keychain.delete(host.keyPassKey)
        hosts.removeAll { $0.id == host.id }
        ScriptStore.shared.forget(host)
    }
}

// MARK: - 会话
@MainActor
final class SshSession: ObservableObject {
    @Published var status = "未连接"
    @Published var connected = false
    @Published var pendingFingerprint: String?
    @Published var pendingMismatch = false
    private var fingerprintContinuation: CheckedContinuation<Bool, Never>?
    private var connection: SshConnection?
    private var shell: SshShell?
    private var cancelToken: CancelToken?
    private var task: Task<Void, Never>?
    /// 连接代次：旧连接的迟到回调不许改新连接的状态（断线重连竞态）。
    private var generation = 0
    weak var terminalView: TerminalView?
    var cols = 80
    var rows = 24
    @Published var ctrlArmed = false
    @Published private(set) var connecting = false

    func connect(host: SshHost) {
        disconnect()
        generation += 1
        let gen = generation
        let login: SshLogin
        do {
            login = try SshAuth.login(host: host)
        } catch {
            status = "连接失败：\(error.localizedDescription)"
            printNotice(["连接失败：\(error.localizedDescription)"], generation: gen)
            return
        }
        status = "连接中…（先校验指纹，再认证）"
        connecting = true
        let cancelToken = CancelToken()
        self.cancelToken = cancelToken
        let verifier = SshHostKeyVerifier(host: host) { [weak self] fp, mismatch in
            await self?.askFingerprint(fp, mismatch: mismatch) ?? false
        }
        task = Task { [weak self] in
            do {
                let connection = try await sshConnect(
                    request: login, verifier: verifier, cancel: cancelToken)
                guard let self, self.generation == gen else {
                    await connection.close()
                    return
                }
                self.connection = connection
                self.status = "已连接 \(host.masked)"
                self.connected = true
                self.connecting = false
                LinLog.shared.add("SSH", "已连接 \(host.name) \(host.masked)")
                let shell = try await connection.openShell(
                    cols: UInt32(clamping: self.cols), rows: UInt32(clamping: self.rows))
                guard self.generation == gen else { return }
                self.shell = shell
                // 打开期间视图可能已经排好版、换了尺寸。
                self.resize(cols: self.cols, rows: self.rows)
                while let output = try await shell.nextOutput() {
                    guard self.generation == gen else { return }
                    self.terminalView?.feed(byteArray: [UInt8](output)[...])
                }
                self.sessionEnded(generation: gen)
            } catch {
                guard let self, self.generation == gen else { return }
                self.connecting = false
                let reasons = SshCoreText.lines(error)
                let summary = reasons.joined(separator: "；")
                if self.connected {
                    self.sessionEnded(generation: gen)
                    self.printNotice(["连接已断开：\(summary)"], generation: gen)
                    LinLog.shared.add("SSH", "连接已断开 \(host.name)：\(summary)")
                    return
                }
                self.status = "连接失败：\(reasons.last ?? "")"
                self.printNotice(
                    reasons.count == 1 ? ["连接失败：\(summary)"]
                        : ["连接失败，共尝试 \(reasons.count) 次："]
                            + reasons.enumerated().map { "\($0.offset + 1). \($0.element)" },
                    generation: gen)
                LinLog.shared.add("SSH", "连接失败 \(host.name)：\(summary)")
            }
        }
    }

    private func sessionEnded(generation gen: Int) {
        guard generation == gen else { return }
        status = "已断开"
        connected = false
        shell = nil
        if let connection {
            Task { await connection.close() }
            self.connection = nil
        }
    }

    /// 把完整说明写进终端屏幕（顶栏只有一行，会截断）；可用“复制屏”带走。
    private func printNotice(_ lines: [String], generation gen: Int) {
        Task { [weak self] in
            // 刚进页面就失败时终端视图还没排好版，等它有了尺寸再写。
            for _ in 0..<20 where (self?.terminalView?.bounds.width ?? 0) <= 0 {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard let self, self.generation == gen else { return }
            self.terminalView?.feed(
                text: "\r\n\u{1B}[91m" + lines.joined(separator: "\r\n") + "\u{1B}[0m\r\n")
        }
    }

    private func askFingerprint(_ fp: String, mismatch: Bool) async -> Bool {
        pendingMismatch = mismatch
        pendingFingerprint = fp
        let ok = await withCheckedContinuation { cont in
            fingerprintContinuation = cont
        }
        pendingFingerprint = nil
        return ok
    }
    func answerFingerprint(_ trust: Bool) {
        fingerprintContinuation?.resume(returning: trust)
        fingerprintContinuation = nil
    }

    /// 切后台回来自动重绘不白屏（梦盒 v21 refreshTerminal 的 iOS 等价）。
    func redraw() {
        guard let view = terminalView else { return }
        view.setNeedsDisplay()
        view.setNeedsLayout()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak view] in
            view?.setNeedsDisplay()
        }
        if connected {
            resize(cols: cols, rows: rows)
        }
    }

    /// 复制屏/复制全部：从 SwiftTerm 缓冲区读纯文本（仿梦盒按钮复制）。
    func screenText(all: Bool) -> String {
        guard let view = terminalView else { return "" }
        let terminal = view.getTerminal()
        let start = all ? 0 : terminal.buffer.yDisp
        // yBase 是 internal，改为探测：从 0 往下读到 getLine 为 nil（上限回滚+屏高）
        var end = terminal.buffer.yDisp + terminal.rows
        if all {
            end = start
            while end < start + 4000 + terminal.rows,
                  terminal.getLine(row: end) != nil { end += 1 }
        }
        var lines: [String] = []
        for row in start..<max(start, end) {
            lines.append(terminal.getLine(row: row)?
                .translateToString(trimRight: true) ?? "")
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    /// 方向键：vim、less 等开了“应用光标模式”时要发 ESC O，平时发 ESC [。
    func sendArrow(_ final: UInt8) {
        let app = terminalView?.getTerminal().applicationCursor ?? false
        send([0x1B, app ? 0x4F : 0x5B, final])
    }

    func send(_ bytes: [UInt8]) {
        guard let shell else { return }
        var data = bytes
        if ctrlArmed, data.count == 1 {
            let c = data[0]
            if c >= 97 && c <= 122 { data = [c - 96] }
            else if c >= 65 && c <= 90 { data = [c - 64] }
            ctrlArmed = false
        }
        shell.write(data: Data(data))
    }
    func sendText(_ text: String) { send([UInt8](text.utf8)) }
    func resize(cols: Int, rows: Int) {
        self.cols = cols; self.rows = rows
        shell?.resize(cols: UInt32(clamping: cols), rows: UInt32(clamping: rows))
    }
    func disconnect() {
        generation += 1
        // Must resume any pending continuation before tearing down to avoid
        // Swift runtime fatal error ("leaked its continuation").
        if let cont = fingerprintContinuation {
            fingerprintContinuation = nil
            pendingFingerprint = nil
            cont.resume(returning: false)
        }
        cancelToken?.cancel()
        cancelToken = nil
        task?.cancel()
        task = nil
        shell = nil
        connected = false
        connecting = false
        if let connection {
            Task { await connection.close() }
            self.connection = nil
        }
    }
}

// MARK: - SwiftTerm 桥
struct TerminalBridge: UIViewRepresentable {
    let session: SshSession
    func makeCoordinator() -> Coordinator { Coordinator(session: session) }
    func makeUIView(context: Context) -> TerminalView {
        let view = TerminalView(frame: .zero)
        view.terminalDelegate = context.coordinator
        view.nativeBackgroundColor = UIColor(TermDark.bg)
        view.nativeForegroundColor = UIColor(TermDark.text)
        view.font = UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        // 页面底部已有自己的功能键条，SwiftTerm 自带的那排会把它盖住。
        view.inputAccessoryView = nil
        session.terminalView = view
        DispatchQueue.main.async { _ = view.becomeFirstResponder() }
        return view
    }
    func updateUIView(_ view: TerminalView, context: Context) {
        session.terminalView = view
    }
    final class Coordinator: NSObject, TerminalViewDelegate {
        let session: SshSession
        init(session: SshSession) { self.session = session }
        func send(source: TerminalView, data: ArraySlice<UInt8>) {
            Task { @MainActor in session.send([UInt8](data)) }
        }
        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
            Task { @MainActor in session.resize(cols: newCols, rows: newRows) }
        }
        func setTerminalTitle(source: TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func scrolled(source: TerminalView, position: Double) {}
        func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
            if let url = URL(string: link) { UIApplication.shared.open(url) }
        }
        func bell(source: TerminalView) {}
        func clipboardCopy(source: TerminalView, content: Data) {
            UIPasteboard.general.string = String(data: content, encoding: .utf8)
        }
        func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }
}

func termCommandIcon(_ title: String) -> (String, SwiftUI.Color) {
    if title.contains("体检") { return ("stethoscope", .green) }
    if title.contains("日志") { return ("doc.text.fill", .orange) }
    if title.contains("重启") { return ("arrow.clockwise.circle.fill", .cyan) }
    if title.contains("换") { return ("arrow.triangle.2.circlepath", .pink) }
    if title.contains("测速") { return ("gauge.with.dots.needle.67percent", .yellow) }
    if title.contains("网关") { return ("network", .mint) }
    return ("terminal.fill", .teal)
}

private enum TermPage: String, CaseIterable, Identifiable {
    case servers, scripts, migration
    var id: String { rawValue }
    var title: String {
        switch self {
        case .servers: return "服务器"
        case .scripts: return "脚本"
        case .migration: return "迁移备份"
        }
    }
    var tab: String { self == .migration ? "迁移" : title }
    var hint: String { self == .scripts ? "点仓鼠就开跑" : "换机或重装时用" }
    var icon: String {
        switch self {
        case .servers: return "ico-tab-srv"
        case .scripts: return "ico-tq"
        case .migration: return "ico-tab-mig"
        }
    }
}

/// 选中的卡片外圈有一道光绕着走。
private struct GlowBorder: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var turning = false
    var body: some View {
        let accent = TermTheme.accent
        GeometryReader { proxy in
            let side = proxy.size.width * 1.5
            AngularGradient(
                stops: [.init(color: accent.opacity(0), location: 0.5),
                        .init(color: accent, location: 0.75),
                        .init(color: SwiftUI.Color(hex: 0xF9A8D4), location: 0.9),
                        .init(color: accent.opacity(0), location: 1)],
                center: .center)
                .frame(width: side, height: side)
                .rotationEffect(.degrees(turning ? 360 : 0))
                .animation(reduceMotion ? nil
                           : .linear(duration: 3.6).repeatForever(autoreverses: false),
                           value: turning)
                .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
        }
        .mask(RoundedRectangle(cornerRadius: 20).strokeBorder(lineWidth: 2))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { turning = true }
    }
}

// MARK: - 服务器列表
struct SshTerminalListView: View {
    @ObservedObject private var store = SshHostStore.shared
    @State private var editing: SshHost?
    @State private var showAdd = false
    @State private var passphrase = ""
    @State private var passphrase2 = ""
    @State private var page = TermPage.servers
    @State private var showLook = false
    @State private var showFx = false
    /// 选中的卡片，外圈亮一道光。
    @State private var selected: String?
    /// 正在拨转盘的那台。
    @State private var dialing: String?
    @State private var terminal: SshHost?
    @State private var line = TermLine(command: "", output: "")
    @State private var hops = 0
    @State private var route: ScriptRoute?
    @Environment(\.scenePhase) private var scenePhase
    @State private var migTab = 0
    @State private var showIP = UserDefaults.standard.bool(forKey: "sshtty_show_ip")
    @State private var pasteText = ""
    @State private var showExport = false
    @State private var showImport = false
    @State private var exportURL: URL?
    @State private var exportText = ""
    @State private var message = ""
    @State private var errorMessage = ""
    @State private var importing = false
    @State private var importProgress = 0.0
    @State private var importStatus = ""
    @State private var importCancel: SshImportCancel?
    @State private var deleteTarget: SshHost?

    var body: some View {
        ZStack {
            TermBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(spacing: 0) {
                        header
                        TypingWindow(line: line)
                    }
                    switch page {
                    case .servers:
                        serverList
                    case .scripts:
                        ScriptsPage(open: { route = $0 }, addHost: { showAdd = true }, say: say)
                    case .migration:
                        migrationPage
                    }
                    if let notice = store.storeNotice {
                        Text(notice).font(.footnote).foregroundStyle(TermTheme.warn)
                    }
                }
                .padding(.horizontal, 14).padding(.top, 8)
                .padding(.bottom, 100)
            }
            .id(page)
            .scrollDismissesKeyboard(.interactively)
            // 没有导航栏，内容上滑时别叠到状态栏的时间上。
            .overlay(alignment: .top) {
                TermTheme.bg.frame(height: 0)
                    .background(TermTheme.bg.ignoresSafeArea(edges: .top))
            }
            VStack {
                Spacer()
                tabBar
            }
            .ignoresSafeArea(.keyboard, edges: .bottom)
        }
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(item: $route) {
            OneClickView(host: $0.host, script: $0.script, autostart: $0.autostart)
        }
        .navigationDestination(item: $terminal) { SshTerminalView(host: $0) }
        .onDisappear { TermFx.shared.covered = true }
        .onAppear {
            TermFx.shared.covered = false
            if line.command.isEmpty {
                selected = store.hosts.first?.id
                greet()
            }
            ScriptRunner.shared.resume()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { ScriptRunner.shared.resume() }
        }
        .sheet(isPresented: $showLook) { LookSheet() }
        .sheet(isPresented: $showFx) { FxSheet() }
        .sheet(isPresented: $showAdd) { SshHostEditView(host: nil) }
        .sheet(item: $editing) { SshHostEditView(host: $0) }
        .sheet(isPresented: $showExport) {
            if let exportURL {
                ShareSheet(items: [exportURL])
            }
        }
        .alert("删除这台服务器的保存记录？",
               isPresented: Binding(get: { deleteTarget != nil },
                                    set: { if !$0 { deleteTarget = nil } })) {
            Button("删除", role: .destructive) {
                if let t = deleteTarget { store.delete(t) }
                deleteTarget = nil
            }
            Button("取消", role: .cancel) { deleteTarget = nil }
        }
        .fileImporter(isPresented: $showImport,
                      allowedContentTypes: [.data, .json, .plainText]) { result in
            switch result {
            case .success(let url):
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    let data = try Data(contentsOf: url)
                    runImport(data)
                } catch {
                    errorMessage = "导入失败：\(error.localizedDescription)"
                }
            case .failure(let e):
                errorMessage = "导入失败：\(e.localizedDescription)"
            }
        }
    }

    private func say(_ command: String, _ output: String) {
        line = TermLine(command: command, output: output, stamp: line.stamp + 1)
        hops += 1
    }
    private func greet() {
        switch page {
        case .servers:
            if let host = store.hosts.first(where: { $0.id == selected }) {
                say("ssh \(host.displayName)", "拨右边的转盘，可以编辑、删除")
            } else {
                say("服务器", store.hosts.isEmpty ? "先添加一台" : "选一台服务器")
            }
        case .scripts: say("脚本", "点服务器名可以换一台")
        case .migration: say("迁移备份", "导出或导入备份包")
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(page.title).font(.title.bold()).foregroundStyle(TermTheme.text)
                    .accessibilityAddTraits(.isHeader)
                Text(page == .servers ? "\(store.hosts.count) 台已保存" : page.hint)
                    .font(.footnote).foregroundStyle(TermTheme.sub)
            }
            Spacer()
            PetView(width: 46)
                .hop(hops)
                .frame(maxHeight: .infinity, alignment: .bottom)
            roundButton(showIP ? "eye" : "eye.slash", showIP ? "隐藏 IP" : "显示 IP") {
                showIP.toggle()
                UserDefaults.standard.set(showIP, forKey: "sshtty_show_ip")
            }
            roundButton("fireworks", "背景动画：下雨和烟花") { showFx = true }
            roundButton("paintpalette", "外观：换排版和背景") { showLook = true }
        }
        .frame(height: 58)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }
    private func roundButton(_ symbol: String, _ label: String,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.body)
                .foregroundStyle(TermTheme.accent)
                .frame(width: 44, height: 44)
                .background(TermTheme.control, in: Circle())
                .overlay(Circle().strokeBorder(TermTheme.line, lineWidth: 1))
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(label)
    }

    private var tabBar: some View {
        HStack(spacing: 0) {
            ForEach(TermPage.allCases) { item in
                let selected = item == page
                Button {
                    guard page != item else { return }
                    page = item
                    greet()
                    if item == .scripts { ScriptRunner.shared.resume() }
                } label: {
                    VStack(spacing: 1) {
                        HamImage(name: item.icon, width: 44, height: 30)
                            .hop(selected)
                        Text(item.tab).font(.footnote.weight(selected ? .bold : .regular))
                            .foregroundStyle(selected ? TermTheme.text : TermTheme.sub)
                    }
                    .frame(maxWidth: .infinity, minHeight: 58)
                    .background(selected ? TermTheme.selected : .clear, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(PressStyle())
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(5)
        .background(TermTheme.sheet.opacity(0.94), in: Capsule())
        .overlay(Capsule().strokeBorder(TermTheme.line, lineWidth: 1))
        .shadow(color: .black.opacity(0.14), radius: 11, y: 5)
        .frame(maxWidth: 412)
        .padding(.horizontal, 14).padding(.bottom, 6)
        .dynamicTypeSize(...DynamicTypeSize.large)
    }

    private var serverList: some View {
        VStack(alignment: .leading, spacing: 10) {
            if store.hosts.isEmpty {
                Text("还没有保存的服务器\n点右下角的小仓鼠加第一台")
                    .font(.subheadline).foregroundStyle(TermTheme.sub)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 26)
            }
            ForEach(store.hosts) { host in
                serverCard(host)
            }
            Button { showAdd = true } label: {
                HStack(spacing: 10) {
                    Spacer()
                    Text("添加服务器").font(.subheadline)
                        .foregroundStyle(TermTheme.accent)
                    HamImage(name: "ico-add", width: 58)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle(scale: 0.97))
            if !errorMessage.isEmpty {
                Text(errorMessage).font(.footnote).foregroundStyle(TermTheme.danger)
            }
        }
    }

    private func addrText(_ host: SshHost) -> String {
        if showIP, let addr = Keychain.get(host.addrKey), !addr.isEmpty {
            return "\(host.user)@\(addr):\(host.port)"
        }
        return host.masked
    }

    private func serverCard(_ host: SshHost) -> some View {
        let hasKey = !(Keychain.get(host.secretKey) ?? "").isEmpty && host.useKey
        let hasPassword = !(Keychain.get(host.passwordKey) ?? "").isEmpty
            || (!host.useKey && !(Keychain.get(host.secretKey) ?? "").isEmpty)
        let isSelected = selected == host.id
        return HStack(spacing: 10) {
            Button {
                withAnimation(.easeOut(duration: 0.2)) { selected = host.id }
                greet()
            } label: {
                HStack(spacing: 11) {
                    PetView(width: 48)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(host.displayName)
                            .font(.headline).foregroundStyle(TermTheme.text)
                            .lineLimit(1)
                        Text("\(addrText(host)) · \(hasKey ? "私钥登录" : (hasPassword ? "密码已保存" : "无密码"))")
                            .font(.footnote).foregroundStyle(TermTheme.sub)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            DialButton(name: host.displayName, active: dialing == host.id,
                       hint: host.id == store.hosts.first?.id,
                       touched: { dialing = host.id }) { manage(host, $0) }
        }
        .padding(.leading, 14).padding(.trailing, 10).padding(.vertical, 8)
        .termCard()
        .overlay { if isSelected { GlowBorder() } }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
            TermFx.shared.cards[host.id] = $0
        }
        .onDisappear { TermFx.shared.cards[host.id] = nil }
    }

    private func manage(_ host: SshHost, _ action: DialAction) {
        selected = host.id
        switch action {
        case .connect:
            terminal = host
        case .edit:
            say("编辑 \(host.displayName)", "改好点保存")
            editing = host
        case .delete:
            say("删除 \(host.displayName)", "先确认一下")
            deleteTarget = host
        }
    }

    private var migrationPage: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("换机或卸载重装时用：迁移包由你的口令加密，导入后服务器和私钥一起恢复，服务器端不用改。口令忘了无法恢复。")
                .font(.caption).foregroundStyle(TermTheme.sub)
            HStack(spacing: 14) {
                Spacer()
                OvalTab(title: "导出", selected: migTab == 0) { migTab = 0 }
                OvalTab(title: "导入", selected: migTab == 1) { migTab = 1 }
                Spacer()
            }
            .padding(.vertical, 8)
            if migTab == 0 {
                fieldLabel("设置备份口令（至少 12 位）")
                SecureField("", text: $passphrase,
                            prompt: Text("备份口令").foregroundColor(TermTheme.sub))
                    .termField()
                fieldLabel("再输一遍")
                SecureField("", text: $passphrase2,
                            prompt: Text("重复备份口令").foregroundColor(TermTheme.sub))
                    .termField()
                if passphrase.count >= 12 && !passphrase2.isEmpty && passphrase != passphrase2 {
                    Text("两次输入的口令不一致").font(.caption)
                        .foregroundStyle(TermTheme.danger)
                }
                HStack(spacing: 10) {
                    GoButton(
                        title: "导出迁移包文件",
                        disabled: passphrase.count < 12 || passphrase != passphrase2
                            || store.hosts.isEmpty) { doExport() }
                }
                .padding(.top, 10)
                if !exportText.isEmpty {
                    fieldLabel("迁移包文本（兜底，也可整段复制存到安全的地方）")
                    TextEditor(text: .constant(exportText))
                        .font(.caption2.monospaced())
                        .foregroundStyle(TermTheme.text)
                        .scrollContentBackground(.hidden)
                        .frame(height: 90)
                        .padding(8)
                        .background(TermTheme.control,
                                    in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(TermTheme.line, lineWidth: 1))
                    MiniButton(title: "复制迁移包") {
                        UIPasteboard.general.string = exportText
                        message = "已复制迁移包"
                    }
                }
            } else {
                fieldLabel("粘贴迁移包")
                TextEditor(text: $pasteText)
                    .font(.caption2.monospaced())
                    .foregroundStyle(TermTheme.text)
                    .scrollContentBackground(.hidden)
                    .frame(height: 100)
                    .padding(8)
                    .background(TermTheme.control,
                                in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(TermTheme.line, lineWidth: 1))
                fieldLabel("备份口令")
                SecureField("", text: $passphrase,
                            prompt: Text("导出时设的口令").foregroundColor(TermTheme.sub))
                    .termField()
                HStack(spacing: 10) {
                    GoButton(
                        title: "导入（与现有合并）",
                        disabled: passphrase.isEmpty
                            || pasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || importing) { doPasteImport() }
                    MiniButton(title: "选择文件导入") { showImport = true }
                        .disabled(passphrase.isEmpty || importing)
                }
                .padding(.top, 10)
                if importing {
                    ProgressView(value: importProgress).tint(TermTheme.accent)
                    HStack {
                        Text(importStatus).font(.caption2)
                            .foregroundStyle(TermTheme.sub)
                        Spacer()
                        Button("取消导入") { importCancel?.cancel() }
                            .font(.caption).foregroundStyle(TermTheme.danger)
                    }
                }
            }
            if !message.isEmpty {
                Text(message).font(.caption)
                    .foregroundStyle(TermTheme.ok)
                    .textSelection(.enabled)
            }
            if !errorMessage.isEmpty {
                Text(errorMessage).font(.caption).foregroundStyle(TermTheme.danger)
                    .textSelection(.enabled)
            }
        }
        .padding(14)
        .termCard()
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(TermTheme.sub)
            .padding(.top, 8)
    }

    private func doPasteImport() {
        var cleaned = pasteText.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("\"") && cleaned.hasSuffix("\"") && cleaned.count > 2 {
            let inner = String(cleaned.dropFirst().dropLast())
            if let unescaped = try? JSONDecoder().decode(String.self, from: Data(cleaned.utf8)) {
                cleaned = unescaped
            } else if inner.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{") {
                cleaned = inner
            }
        }
        runImport(Data(cleaned.utf8), clearPaste: true)
    }
    private func runImport(_ data: Data, clearPaste: Bool = false) {
        guard !importing else { return }
        importing = true; importProgress = 0
        importStatus = "准备导入…"; message = ""; errorMessage = ""
        let token = SshImportCancel(); importCancel = token
        let pass = passphrase
        Task.detached(priority: .userInitiated) {
            do {
                let imported = try SshMigration.importData(data, passphrase: pass,
                    progress: { value, status in
                        Task { @MainActor in
                            importProgress = value; importStatus = status
                        }
                    }, cancel: token)
                await MainActor.run {
                    let stat = store.mergeImported(imported)
                    importing = false
                    importProgress = 1
                    message = "已导入 \(stat.added + stat.updated) 台服务器，现有共 \(stat.total) 台。"
                        + (stat.updated > 0
                           ? "其中覆盖了本机已有的 \(stat.updated) 台（以迁移包内容为准）。" : "")
                        + (stat.keysReplaced > 0
                           ? "另有 \(stat.keysReplaced) 台的主机指纹被迁移包覆盖。" : "")
                    passphrase = ""; passphrase2 = ""
                    if clearPaste { pasteText = "" }
                }
            } catch {
                await MainActor.run {
                    importing = false
                    errorMessage = "导入失败：\(error.localizedDescription)"
                }
            }
        }
    }
    private func doExport() {
        message = ""; errorMessage = ""
        do {
            let data = try SshMigration.exportData(passphrase: passphrase)
            exportText = String(decoding: data, as: UTF8.self)
            let fmt = DateFormatter()
            fmt.locale = Locale(identifier: "en_US_POSIX")
            fmt.dateFormat = "yyyyMMdd-HHmmss"
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("dreambox-sshtty-backup-\(fmt.string(from: Date())).json")
            try data.write(to: url)
            exportURL = url
            showExport = true
            message = "已导出 \(store.hosts.count) 台服务器。把迁移包文件传到新机或梦盒，选文件导入即可；口令别忘。"
        } catch {
            errorMessage = "导出失败：\(error.localizedDescription)"
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

// MARK: - 编辑服务器（字段对齐梦盒表单：名称可空/带宽/密码眼睛/登录方式/私钥三按钮）
struct SshHostEditView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var host: SshHost
    @State private var address = ""
    @State private var password = ""
    @State private var secret = ""
    @State private var keyPassphrase = ""
    @State private var generatedPublic = ""
    @State private var showPassword = false
    @State private var clearKeyFlag = false
    @State private var formMessage = ""
    @FocusState private var focusedCommand: String?
    private let isNew: Bool
    private let hadPassword: Bool
    private let hadKey: Bool

    init(host: SshHost?) {
        _host = State(initialValue: host ?? SshHost(name: "", user: "root"))
        isNew = host == nil
        hadPassword = host.map {
            !(Keychain.get($0.passwordKey) ?? "").isEmpty
                || (!$0.useKey && !(Keychain.get($0.secretKey) ?? "").isEmpty)
        } ?? false
        hadKey = host.map {
            $0.useKey && !(Keychain.get($0.secretKey) ?? "").isEmpty
        } ?? false
    }
    private var canSave: Bool {
        !address.isEmpty || !isNew
    }
    var body: some View {
        NavigationStack {
            ZStack {
                TermBackground()
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(isNew ? "添加服务器" : "编辑服务器")
                                .font(.title3.bold()).foregroundStyle(TermTheme.text)
                            Text("密码保存在手机里（加密），只在本机用。编辑时密码留空表示不改。")
                                .font(.caption).foregroundStyle(TermTheme.sub)
                            formCard(proxy: proxy)
                            if !formMessage.isEmpty {
                                Text(formMessage).font(.caption)
                                    .foregroundStyle(TermTheme.danger)
                            }
                        }
                        .padding(14)
                        .padding(.bottom, 30)
                    }
                }
            }
            .navigationTitle(isNew ? "添加服务器" : "编辑服务器")
            .navigationBarTitleDisplayMode(.inline)
            .termNavBar()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .foregroundStyle(TermTheme.sub)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button { save() } label: {
                        Text("保存").font(.subheadline.bold())
                            .foregroundStyle(TermTheme.onGo)
                            .padding(.horizontal, 22).padding(.vertical, 7)
                            .background(TermTheme.gradient, in: Capsule())
                            .opacity(canSave ? 1 : 0.45)
                    }
                    .disabled(!canSave)
                }
            }
        }
        .preferredColorScheme(TermLook.shared.skin.scheme)
    }

    private func save() {
        if host.name.isEmpty { host.name = address }
        if host.user.isEmpty { host.user = "root" }
        if host.bw < 10 { host.bw = 1000 }
        if clearKeyFlag {
            Keychain.delete(host.secretKey)
            Keychain.delete(host.keyPassKey)
            secret = ""
            keyPassphrase = ""
        }
        let kp: String? = host.useKey && !secret.isEmpty
            ? keyPassphrase : (isNew ? "" : nil)
        SshHostStore.shared.upsert(host, address: address, secret: secret,
                                   keyPassphrase: kp, password: password)
        dismiss()
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(TermTheme.sub)
            .padding(.top, 10)
    }

    private func formCard(proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            label("名称（可空，如：美西4837）")
            TextField("", text: $host.name,
                      prompt: Text("美西4837").foregroundColor(TermTheme.sub))
                .termField()
            label("IP / 域名 *")
            TextField("", text: $address,
                      prompt: Text(isNew ? "服务器 IP 或域名" : "已保存，留空不改")
                        .foregroundColor(TermTheme.sub))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                .termField()
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    label("端口")
                    TextField("", value: $host.port, format: .number.grouping(.never),
                              prompt: Text("22").foregroundColor(TermTheme.sub))
                        .keyboardType(.numberPad)
                        .termField()
                }
                VStack(alignment: .leading, spacing: 4) {
                    label("用户名")
                    TextField("", text: $host.user,
                              prompt: Text("root").foregroundColor(TermTheme.sub))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .termField()
                }
                VStack(alignment: .leading, spacing: 4) {
                    label("带宽 Mbps")
                    TextField("", value: $host.bw, format: .number.grouping(.never),
                              prompt: Text("1000").foregroundColor(TermTheme.sub))
                        .keyboardType(.numberPad)
                        .termField()
                }
            }
            Text("带宽按套餐填（一键调优按它算缓冲），如 4837 填 1000。")
                .font(.caption2).foregroundStyle(TermTheme.sub)
                .padding(.top, 6)
            label("密码")
            HStack(spacing: 10) {
                Group {
                    if showPassword {
                        TextField("", text: $password,
                                  prompt: Text(hadPassword ? "已保存，留空不改" : "服务器密码")
                                    .foregroundColor(TermTheme.sub))
                    } else {
                        SecureField("", text: $password,
                                    prompt: Text(hadPassword ? "已保存，留空不改" : "服务器密码")
                                        .foregroundColor(TermTheme.sub))
                    }
                }
                .termField()
                MiniButton(title: showPassword ? "隐藏" : "显示") { showPassword.toggle() }
            }
            label("登录方式")
            HStack(spacing: 14) {
                OvalTab(title: "密码登录", selected: !host.useKey) {
                    host.useKey = false
                }
                OvalTab(title: "私钥登录",
                        selected: host.useKey) { host.useKey = true }
            }
            if host.useKey {
                Text("优先用私钥，密码兜底。").font(.caption).foregroundStyle(TermTheme.sub)
                    .padding(.top, 6)
            }
            if host.useKey {
                label("私钥（粘贴导入，或点下面在手机上生成；编辑时留空表示不改）")
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $secret)
                        .font(.caption2.monospaced())
                        .foregroundStyle(TermTheme.text)
                        .scrollContentBackground(.hidden)
                        .frame(height: 100)
                        .padding(8)
                        .background(TermTheme.control,
                                    in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(TermTheme.line, lineWidth: 1))
                    if secret.isEmpty {
                        Text(hadKey && !clearKeyFlag
                             ? "已保存私钥，留空不改；粘贴新私钥即替换"
                             : "-----BEGIN OPENSSH PRIVATE KEY-----")
                            .font(.caption2.monospaced())
                            .foregroundStyle(TermTheme.sub)
                            .padding(.horizontal, 14).padding(.vertical, 16)
                            .allowsHitTesting(false)
                    }
                }
                label("私钥口令（无口令留空；换钥时按新钥的口令填）")
                SecureField("", text: $keyPassphrase,
                            prompt: Text("私钥口令").foregroundColor(TermTheme.sub))
                    .termField()
                HStack(spacing: 10) {
                    MiniButton(title: "🔑 生成新密钥") { generate() }
                    MiniButton(title: "查看公钥") { showPublic() }
                    MiniButton(title: "清除私钥", danger: true) {
                        clearKeyFlag = true
                        secret = ""
                        generatedPublic = ""
                        formMessage = "已标记清除私钥，点保存生效。"
                    }
                }
                .padding(.top, 10)
                if !generatedPublic.isEmpty {
                    Text("公钥（整行复制，贴到服务器的 ~/.ssh/authorized_keys）：")
                        .font(.caption).foregroundStyle(TermTheme.sub)
                        .padding(.top, 8)
                    Text(generatedPublic)
                        .font(.caption2.monospaced())
                        .foregroundStyle(TermTheme.ok)
                        .textSelection(.enabled)
                    GoButton(title: "复制公钥") {
                        UIPasteboard.general.string = generatedPublic
                        formMessage = "已复制公钥"
                    }
                    .padding(.top, 6)
                }
            }
            if !host.fingerprint.isEmpty {
                label("主机指纹")
                Text(host.fingerprint).font(.caption2.monospaced())
                    .foregroundStyle(TermTheme.accent).textSelection(.enabled)
                MiniButton(title: "清除指纹记录", danger: true) {
                    host.fingerprint = ""
                    host.hostKeyRecord = ""
                }
                .padding(.top, 6)
            }
            commandsSection(proxy: proxy)
            Button { save() } label: {
                Text("保存").font(.headline)
                    .foregroundStyle(TermTheme.onGo)
                    .frame(maxWidth: .infinity).padding(.vertical, 13)
                    .background(TermTheme.gradient, in: Capsule())
                    .opacity(canSave ? 1 : 0.45)
            }
            .buttonStyle(.plain)
            .disabled(!canSave)
            .padding(.top, 16)
            MiniButton(title: "取消") { dismiss() }
                .padding(.top, 8)
        }
        .padding(14)
        .termCard()
    }


    private func commandsSection(proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            label("终端一键命令（可自定义，会话页顶部按钮）")
            ForEach($host.commands) { $cmd in
                HStack(alignment: .top, spacing: 10) {
                    let (icon, color) = termCommandIcon(cmd.title)
                    Image(systemName: icon)
                        .font(.body).foregroundStyle(color)
                        .frame(width: 38, height: 38)
                        .background(TermTheme.control, in: Circle())
                        .overlay(Circle().stroke(color.opacity(0.55), lineWidth: 1.2))
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("", text: $cmd.title,
                                  prompt: Text("按钮名").foregroundColor(TermTheme.sub))
                            .font(.subheadline.bold())
                            .termField()
                            .focused($focusedCommand, equals: cmd.id)
                        TextField("", text: $cmd.command,
                                  prompt: Text("命令").foregroundColor(TermTheme.sub))
                            .font(.caption.monospaced())
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .termField()
                    }
                    Button {
                        host.commands.removeAll { $0.id == cmd.id }
                    } label: {
                        Image(systemName: "minus.circle.fill")
                            .foregroundStyle(TermTheme.danger)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 10)
                }
                .padding(12)
                .background(TermTheme.strip,
                            in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(TermTheme.line, lineWidth: 1))
                .id(cmd.id)
            }
            Button {
                let new = SshQuickCommand(title: "新命令", command: "")
                host.commands.append(new)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    withAnimation { proxy.scrollTo(new.id, anchor: .center) }
                    focusedCommand = new.id
                }
            } label: {
                Label("加一个", systemImage: "plus").font(.subheadline.bold())
                    .foregroundStyle(TermTheme.accent)
                    .padding(.horizontal, 26).frame(minHeight: 44)
                    .background(TermTheme.control, in: Capsule())
                    .overlay(Capsule().strokeBorder(TermTheme.line, lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
    }

    private func generate() {
        guard let pair = try? generateEd25519() else {
            formMessage = "生成密钥失败，请重试。"
            return
        }
        secret = pair.privateKey
        generatedPublic = pair.publicKey
        host.useKey = true
        clearKeyFlag = false
        formMessage = "新密钥已生成，点保存生效；公钥先复制好，保存后贴到服务器。"
    }
    private func showPublic() {
        let pem = secret.isEmpty ? (Keychain.get(host.secretKey) ?? "") : secret
        guard pem.contains("PRIVATE KEY") else {
            formMessage = "还没有私钥，先粘贴或生成一对。"
            return
        }
        let pass = keyPassphrase.isEmpty ? (Keychain.get(host.keyPassKey) ?? "") : keyPassphrase
        if let pub = SshAuth.extractPublicKeyLine(pem: pem, keyPass: pass) {
            generatedPublic = pub
        } else {
            formMessage = "私钥解析失败（口令不对或不支持该算法导出公钥）。"
        }
    }
}

/// 连接中：仓鼠抱着胡萝卜啃，连上或失败就让开。
private struct ConnectingView: View {
    let host: SshHost
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var frame = 0
    var body: some View {
        VStack(spacing: 14) {
            HamImage(name: "ham-e\(frame)", width: 116)
                .bouncing(!reduceMotion)
            Text("正在连接 \(host.displayName)")
                .font(.headline).foregroundStyle(TermDark.text)
            Text("先核对主机指纹，再登录")
                .font(.footnote).foregroundStyle(TermDark.sub)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(TermDark.bg)
        .transition(.opacity)
        .task {
            while !Task.isCancelled, !reduceMotion {
                try? await Task.sleep(for: .milliseconds(300))
                frame = (frame + 1) % 3
            }
        }
    }
}

/// 复制按钮的“已复制”提示：显示一会儿就恢复原来的文字，再点一次重新计时。
@MainActor
final class CopiedHint: ObservableObject {
    @Published private(set) var key = ""
    private var reset: Task<Void, Never>?

    func show(_ key: String) {
        self.key = key
        reset?.cancel()
        reset = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            self?.key = ""
        }
    }
}

// MARK: - 终端页（顶栏/功能键条对齐 index.html）
struct SshTerminalView: View {
    let host: SshHost
    var initialCommand: String? = nil
    @StateObject private var session = SshSession()
    @Environment(\.scenePhase) private var scenePhase
    @State private var didSendInitial = false
    @StateObject private var copied = CopiedHint()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("\(host.name.isEmpty ? host.masked : host.name) · \(host.masked)")
                    .font(.subheadline.bold()).foregroundStyle(TermDark.text)
                    .lineLimit(1)
                Spacer()
                Text(session.connected ? "已连接" : (session.connecting ? "连接中" : session.status))
                    .font(.caption2)
                    .foregroundStyle(session.connected
                                     ? TermDark.ok
                                     : TermDark.danger)
                    .lineLimit(1)
                termAct(copied.key == "screen" ? "已复制" : "复制屏") {
                    let t = session.screenText(all: false)
                    if !t.isEmpty {
                        UIPasteboard.general.string = t
                        copied.show("screen")
                    }
                }
                termAct(copied.key == "all" ? "已复制" : "复制全部") {
                    let t = session.screenText(all: true)
                    if !t.isEmpty {
                        UIPasteboard.general.string = t
                        copied.show("all")
                    }
                }
                Button {
                    if session.connected {
                        session.disconnect(); session.status = "已断开"
                    } else {
                        didSendInitial = false
                        session.connect(host: host)
                    }
                } label: {
                    Text(session.connected ? "断开" : "连接")
                        .font(.caption)
                        .foregroundStyle(TermDark.danger)
                        .padding(.horizontal, 14).padding(.vertical, 7)
                        .background(TermDark.key,
                                    in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9)
                            .stroke(TermDark.danger.opacity(0.5), lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(TermDark.bar)
            TerminalBridge(session: session)
                .background(TermDark.bg)
                .overlay { if session.connecting { ConnectingView(host: host) } }
                .animation(.easeOut(duration: 0.3), value: session.connecting)
            quickBar
            keyBar
        }
        .background(TermDark.bg.ignoresSafeArea())
        .navigationTitle(host.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(TermDark.bar, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .tint(TermDark.accent)
        .onAppear {
            session.connect(host: host)
        }
        .onDisappear {
            session.disconnect()
        }
        .onChange(of: session.connected) { _, connected in
            guard connected, !didSendInitial,
                  let cmd = initialCommand, !cmd.isEmpty else { return }
            didSendInitial = true
            Task {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                if session.connected { session.sendText(cmd + "\n") }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                session.redraw()
            }
        }
        .alert(session.pendingMismatch ? "⚠️ 主机指纹已变化" : "首次连接 · 主机指纹",
               isPresented: Binding(
                get: { session.pendingFingerprint != nil },
                set: { if !$0 { session.answerFingerprint(false) } })) {
            Button("信任并连接") { session.answerFingerprint(true) }
            Button("取消", role: .cancel) { session.answerFingerprint(false) }
        } message: {
            Text(session.pendingMismatch
                 ? "记录的指纹与现在不一致，指纹校验在认证之前完成，凭据还没发出去。\n现在：\(session.pendingFingerprint ?? "")\n若服务器确实换过密钥，再信任新指纹。"
                 : "指纹校验在认证之前完成，密码/私钥还没发出去。\n\(session.pendingFingerprint ?? "")\n确认是你的服务器再信任，之后指纹变化会直接拒绝。")
        }
    }

    private func termAct(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.caption)
            .foregroundStyle(TermDark.text)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(TermDark.key,
                        in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9)
                .stroke(TermDark.line, lineWidth: 1))
            .buttonStyle(.plain)
    }

    private var quickBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(host.commands) { cmd in
                    let (icon, color) = termCommandIcon(cmd.title)
                    Button {
                        session.sendText(cmd.command + "\n")
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: icon).font(.caption2)
                                .foregroundStyle(color)
                            Text(cmd.title).font(.caption.bold())
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(TermDark.key, in: Capsule())
                        .overlay(Capsule().stroke(color.opacity(0.6), lineWidth: 1.1))
                    }
                    .buttonStyle(.plain)
                    .disabled(!session.connected)
                    .opacity(session.connected ? 1 : 0.45)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
        .background(TermDark.bar)
    }

    private var keyBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                keyButton("ESC") { session.send([0x1B]) }
                keyButton("TAB") { session.send([0x09]) }
                Button("CTRL") {
                    session.ctrlArmed.toggle()
                }
                .font(.caption.monospaced().bold())
                .foregroundStyle(session.ctrlArmed
                                 ? Color(red: 0.08, green: 0.06, blue: 0.11) : .white)
                .frame(minWidth: 44)
                .padding(.horizontal, 10).padding(.vertical, 9)
                .background(session.ctrlArmed
                            ? TermDark.accent
                            : TermDark.key,
                            in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8)
                    .stroke(TermDark.line, lineWidth: 1))
                keyButton("↑") { session.sendArrow(0x41) }
                keyButton("↓") { session.sendArrow(0x42) }
                keyButton("←") { session.sendArrow(0x44) }
                keyButton("→") { session.sendArrow(0x43) }
                keyButton("HOME") { session.send([0x1B, 0x5B, 0x48]) }
                keyButton("END") { session.send([0x1B, 0x5B, 0x46]) }
                keyButton("PGUP") { session.send([0x1B, 0x5B, 0x35, 0x7E]) }
                keyButton("PGDN") { session.send([0x1B, 0x5B, 0x36, 0x7E]) }
                keyButton("⌃C") { session.send([0x03]) }
                keyButton("⌃D") { session.send([0x04]) }
                keyButton("⌃Z") { session.send([0x1A]) }
                keyButton("/") { session.sendText("/") }
                keyButton("|") { session.sendText("|") }
                keyButton("~") { session.sendText("~") }
                keyButton("-") { session.sendText("-") }
                keyButton("粘贴") {
                    if let s = UIPasteboard.general.string {
                        session.sendText(s)
                    }
                }
            }
            .padding(8)
        }
        .background(TermDark.bar)
    }
    private func keyButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.caption.monospaced())
            .foregroundStyle(TermDark.text)
            .frame(minWidth: 44)
            .padding(.horizontal, 10).padding(.vertical, 9)
            .background(TermDark.key,
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .stroke(TermDark.line, lineWidth: 1))
    }
}
