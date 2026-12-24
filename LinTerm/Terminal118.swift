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
        view.nativeBackgroundColor = UIColor(red: 0.027, green: 0.051, blue: 0.122, alpha: 1)
        view.nativeForegroundColor = UIColor(red: 0.92, green: 0.90, blue: 1.0, alpha: 1)
        view.font = UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)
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

// MARK: - 梦盒风主题（配色/布局照 sshtty v22 web/index.html 原文）
enum TermTheme {
    static let bgTop = Color(red: 0.09, green: 0.23, blue: 0.37)      // #173a5e
    static let bgMid = Color(red: 0.04, green: 0.08, blue: 0.19)      // #0a1430
    static let bgBottom = Color(red: 0.03, green: 0.05, blue: 0.14)   // #070d24
    static let cardTop = Color(red: 0.08, green: 0.16, blue: 0.31)    // rgba(21,42,80)
    static let cardBottom = Color(red: 0.04, green: 0.09, blue: 0.19) // rgba(10,22,48)
    static let field = Color(red: 0.05, green: 0.09, blue: 0.20)      // #0d1834
    static let neon = Color(red: 0.40, green: 0.91, blue: 0.98)       // #67e8f9
    static let cyan = Color(red: 0.13, green: 0.83, blue: 0.93)       // #22d3ee
    static let pink = Color(red: 0.98, green: 0.66, blue: 0.83)       // #f9a8d4
    static let sub = Color(red: 0.56, green: 0.71, blue: 0.85)        // #8fb4d8
    static let text = Color(red: 0.92, green: 0.96, blue: 1.0)        // #eaf6ff
    static let green = Color(red: 0.20, green: 0.83, blue: 0.60)      // #34d399
    static let danger = Color(red: 0.99, green: 0.64, blue: 0.71)     // #fda4af
    static var gradient: LinearGradient {
        LinearGradient(colors: [pink, cyan], startPoint: .leading, endPoint: .trailing)
    }
    static var background: RadialGradient {
        RadialGradient(colors: [bgTop, bgMid, bgBottom],
                       center: UnitPoint(x: 0.5, y: -0.1),
                       startRadius: 0, endRadius: 700)
    }
}

struct TermBackground: View {
    var body: some View {
        ZStack {
            TermTheme.bgBottom
            TermTheme.background
        }
        .ignoresSafeArea()
    }
}

/// 仓鼠/图标原图（sshtty web/*.png 打进包内，松散资源文件）
struct HamImage: View {
    let name: String
    var width: CGFloat
    var body: some View {
        if let url = Bundle.main.url(forResource: name, withExtension: "png"),
           let img = UIImage(contentsOfFile: url.path) {
            Image(uiImage: img)
                .resizable().scaledToFit()
                .frame(width: width)
        } else {
            Image(systemName: "terminal.fill")
                .foregroundStyle(TermTheme.neon)
                .frame(width: width, height: width)
        }
    }
}

extension View {
    func termCard() -> some View {
        self.background(
            LinearGradient(colors: [TermTheme.cardTop.opacity(0.88),
                                    TermTheme.cardBottom.opacity(0.94)],
                           startPoint: .top, endPoint: .bottom),
            in: RoundedRectangle(cornerRadius: 22))
            .overlay(RoundedRectangle(cornerRadius: 22)
                .stroke(TermTheme.neon.opacity(0.28), lineWidth: 1))
            .shadow(color: Color(red: 0.22, green: 0.47, blue: 0.86).opacity(0.16),
                    radius: 11)
    }
    func termField() -> some View {
        self.foregroundStyle(.white)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(TermTheme.field, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10)
                .stroke(Color(red: 0.49, green: 0.83, blue: 0.99).opacity(0.25),
                        lineWidth: 1))
    }
    /// 导航栏与页面同底色且不透明，滚动内容不透到栏下叠字（修重影）。
    func termNavBar() -> some View {
        self.toolbarBackground(TermTheme.bgMid, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
    }
}

/// 椭圆 tab（仿梦盒 .tab：选中霓虹描边发光，未选中暗描边）
struct OvalTab: View {
    let title: String
    var image: String? = nil
    var imageHeight: CGFloat = 31
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if let image { HamImage(name: image, width: imageHeight * 0.85) }
                Text(title).font(.subheadline)
                    .fontWeight(selected ? .semibold : .regular)
            }
            .foregroundStyle(selected ? .white : TermTheme.sub)
            .padding(.horizontal, 20).padding(.vertical, 8)
            .background(selected ? TermTheme.cardTop : TermTheme.bgMid.opacity(0.8),
                        in: Ellipse())
            .overlay(Ellipse().stroke(
                selected ? TermTheme.neon.opacity(0.8) : TermTheme.cyan.opacity(0.3),
                lineWidth: 1.5))
            .shadow(color: selected ? TermTheme.cyan.opacity(0.35) : .clear,
                    radius: selected ? 9 : 0)
        }
        .buttonStyle(.plain)
    }
}

/// 粉→青渐变椭圆主按钮（梦盒 .conn-pill / button.main）
struct GradientOvalButton: View {
    let title: String
    var disabled = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.subheadline.bold())
                .foregroundStyle(Color(red: 0.04, green: 0.07, blue: 0.15))
                .padding(.horizontal, 26).padding(.vertical, 10)
                .background(TermTheme.gradient, in: Ellipse())
                .shadow(color: TermTheme.cyan.opacity(0.45), radius: 8)
                .opacity(disabled ? 0.45 : 1)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}

func termCommandIcon(_ title: String) -> (String, SwiftUI.Color) {
    if title.contains("体检") { return ("stethoscope", .green) }
    if title.contains("日志") { return ("doc.text.fill", .orange) }
    if title.contains("重启") { return ("arrow.clockwise.circle.fill", .cyan) }
    if title.contains("换") { return ("arrow.triangle.2.circlepath", .pink) }
    if title.contains("测速") { return ("gauge.with.dots.needle.67percent", .yellow) }
    if title.contains("网关") { return ("network", .mint) }
    return ("terminal.fill", TermTheme.neon)
}

/// 服务器卡片大仓鼠：帧动画轮播（梦盒 pet 随机过日子的简化版）
struct PetView: View {
    @State private var frame = 0
    private let frames = ["ham-f0", "ham-f1", "ham-f2", "ham-f3", "ham-f4",
                          "ham-f5", "ham-f6", "ham-f7", "ham-e0", "ham-e1",
                          "ham-e2", "ham-g0", "ham-g1", "ham-g2", "ham-p0",
                          "ham-r0", "ham-r1"]
    var body: some View {
        HamImage(name: frames[frame % frames.count], width: 124)
            .shadow(color: Color(red: 0.98, green: 0.80, blue: 0.51).opacity(0.35),
                    radius: 5)
            .task {
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 900_000_000)
                    frame = Int.random(in: 0..<frames.count)
                }
            }
    }
}

// MARK: - 服务器列表
struct SshTerminalListView: View {
    @ObservedObject private var store = SshHostStore.shared
    @State private var editing: SshHost?
    @State private var showAdd = false
    @State private var passphrase = ""
    @State private var passphrase2 = ""
    @State private var pageTab = 0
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
                    header
                    HStack {
                        Spacer()
                        HStack(spacing: 14) {
                            OvalTab(title: "服务器 \(store.hosts.count) 台",
                                    image: "ico-tab-srv", imageHeight: 31,
                                    selected: pageTab == 0) { pageTab = 0 }
                            OvalTab(title: "迁移备份",
                                    image: "ico-tab-mig", imageHeight: 35,
                                    selected: pageTab == 1) { pageTab = 1 }
                        }
                        Spacer()
                    }
                    if pageTab == 1 {
                        migrationPage
                    } else {
                        serverList
                    }
                    if let notice = store.storeNotice {
                        Text(notice).font(.caption)
                            .foregroundStyle(Color(red: 0.99, green: 0.83, blue: 0.30))
                    }
                }
                .padding(14)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle("终端")
        .navigationBarTitleDisplayMode(.inline)
        .termNavBar()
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

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Image(systemName: "terminal")
                    .font(.body.bold()).foregroundStyle(TermTheme.neon)
                    .frame(width: 38, height: 38)
                    .background(TermTheme.cardTop, in: Ellipse())
                    .overlay(Ellipse().stroke(TermTheme.neon.opacity(0.45),
                                              lineWidth: 1.5))
                    .shadow(color: TermTheme.cyan.opacity(0.30), radius: 7)
                Text("SSH 终端").font(.title3.bold()).foregroundStyle(TermTheme.text)
                Spacer()
            }
            Text("已保存 \(store.hosts.count) 台 · 显示 IP \(showIP ? "开" : "关")")
                .font(.caption).foregroundStyle(TermTheme.sub)
            HStack {
                Spacer()
                Button {
                    showIP.toggle()
                    UserDefaults.standard.set(showIP, forKey: "sshtty_show_ip")
                } label: {
                    Text(showIP ? "👁 IP 显示中" : "🙈 IP 已隐藏")
                        .font(.subheadline)
                        .foregroundStyle(Color(red: 0.86, green: 0.92, blue: 1.0))
                        .padding(.horizontal, 18).padding(.vertical, 10)
                        .background(TermTheme.cardTop, in: Ellipse())
                        .overlay(Ellipse().stroke(
                            Color(red: 0.49, green: 0.83, blue: 0.99).opacity(0.35),
                            lineWidth: 1.5))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var serverList: some View {
        VStack(alignment: .leading, spacing: 12) {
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
            HStack(spacing: 11) {
                Spacer()
                Text("添加服务器").font(.caption)
                    .foregroundStyle(Color(red: 0.49, green: 0.83, blue: 0.99))
                Button { showAdd = true } label: {
                    ZStack {
                        Circle()
                            .fill(TermTheme.cardTop)
                            .overlay(Circle().stroke(
                                TermTheme.neon.opacity(0.6),
                                style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
                            .frame(width: 54, height: 52)
                            .shadow(color: TermTheme.cyan.opacity(0.35), radius: 8)
                        HamImage(name: "ico-add", width: 58)
                            .offset(y: -8)
                    }
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 4)
            if !errorMessage.isEmpty {
                Text(errorMessage).font(.caption).foregroundStyle(TermTheme.danger)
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
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 7) {
                        Circle().fill(TermTheme.green).frame(width: 9, height: 9)
                            .shadow(color: TermTheme.green, radius: 4)
                        Text(host.name.isEmpty ? host.masked : host.name)
                            .font(.headline).foregroundStyle(TermTheme.text)
                    }
                    Text("\(addrText(host))\(hasKey ? " · 🔑 私钥登录" : (hasPassword ? " · 密码已保存" : " · 无密码"))")
                        .font(.caption).foregroundStyle(TermTheme.sub)
                }
                .padding(.top, 4)
                Spacer()
                VStack(spacing: 3) {
                    PetView()
                    NavigationLink { SshTerminalView(host: host) } label: {
                        Text("连接").font(.subheadline.bold())
                            .foregroundStyle(Color(red: 0.04, green: 0.07, blue: 0.15))
                            .padding(.horizontal, 30).padding(.vertical, 9)
                            .background(TermTheme.gradient, in: Capsule())
                            .shadow(color: TermTheme.cyan.opacity(0.45), radius: 8)
                    }
                    .buttonStyle(.plain)
                }
                .frame(width: 124)
            }
            sectionLabel("一键测试")
            HStack(alignment: .top, spacing: 6) {
                unit(host, tool: .tq, image: "ico-tq", width: 78,
                     color: TermTheme.pink, lab: "TcpQuality", sub: "回程路由")
                unit(host, tool: .ecs, image: "ico-fuse", width: 61,
                     color: Color(red: 0.42, green: 0.94, blue: 0.72),
                     lab: "融合怪", sub: "综合体检")
                unit(host, tool: .ipq, image: "ico-ip", width: 55,
                     color: Color(red: 0.49, green: 0.83, blue: 0.99),
                     lab: "IP 体检", sub: "质量评分")
                unit(host, tool: .nq, image: "ico-nq", width: 80,
                     color: Color(red: 0.99, green: 0.90, blue: 0.54),
                     lab: "一键 NQ", sub: "硬件质量")
                unit(host, tool: .cf, image: "ico-cf", width: 58,
                     color: Color(red: 0.58, green: 0.77, blue: 0.99),
                     lab: "一键 CF", sub: "自动出节点")
            }
            sectionLabel("管理")
            HStack(alignment: .top, spacing: 18) {
                NavigationLink {
                    OneClickView(host: host, tool: .tune, autostart: false)
                } label: {
                    orb(image: "ico-tune", width: 45, lab: "调优",
                        color: Color(red: 0.77, green: 0.71, blue: 0.99))
                }
                .buttonStyle(.plain)
                Button { editing = host } label: {
                    orb(image: "ico-edit", width: 51, lab: "编辑",
                        color: Color(red: 0.77, green: 0.71, blue: 0.99))
                }
                .buttonStyle(.plain)
                Button { deleteTarget = host } label: {
                    orb(image: "ico-del", width: 59, lab: "删除",
                        color: Color(red: 0.98, green: 0.44, blue: 0.52))
                }
                .buttonStyle(.plain)
                Spacer()
            }
            .padding(.horizontal, 4)
        }
        .padding(14)
        .termCard()
    }

    private func sectionLabel(_ text: String) -> some View {
        HStack(spacing: 7) {
            Circle().fill(TermTheme.cyan).frame(width: 8, height: 8)
                .shadow(color: TermTheme.cyan, radius: 4)
            Text(text).font(.caption)
                .foregroundStyle(Color(red: 0.66, green: 0.80, blue: 0.93))
                .kerning(1.5)
        }
        .padding(.top, 10).padding(.bottom, 6)
    }

    /// 一键测试单元：大 blob 点按启动（进页确认），右下小 bud 查看结果。
    private func unit(_ host: SshHost, tool: OneClickTool, image: String,
                      width: CGFloat, color: SwiftUI.Color, lab: String,
                      sub: String) -> some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottomTrailing) {
                NavigationLink {
                    OneClickView(host: host, tool: tool, autostart: true)
                } label: {
                    ZStack {
                        Ellipse()
                            .fill(TermTheme.cardTop)
                            .overlay(Ellipse().stroke(color.opacity(0.4),
                                                      lineWidth: 1.5))
                            .frame(width: 60, height: 58)
                            .shadow(color: TermTheme.cyan.opacity(0.18), radius: 6)
                        HamImage(name: image, width: width)
                            .offset(y: 8)
                    }
                    .frame(width: 64, height: 66)
                }
                .buttonStyle(.plain)
                NavigationLink {
                    OneClickView(host: host, tool: tool, autostart: false)
                } label: {
                    HamImage(name: "ico-del", width: 29)
                        .frame(width: 29, height: 29)
                        .background(TermTheme.cardTop, in: Ellipse())
                        .overlay(Ellipse().stroke(TermTheme.neon.opacity(0.55),
                                                  lineWidth: 1.5))
                        .clipShape(Ellipse())
                }
                .buttonStyle(.plain)
                .offset(x: 4, y: 2)
            }
            Text(lab).font(.caption2)
                .foregroundStyle(Color(red: 0.66, green: 0.80, blue: 0.93))
                .padding(.top, 8)
            Text(sub).font(.system(size: 10))
                .foregroundStyle(Color(red: 0.39, green: 0.53, blue: 0.68))
        }
        .frame(maxWidth: .infinity)
    }

    private func orb(image: String, width: CGFloat, lab: String,
                     color: SwiftUI.Color) -> some View {
        VStack(spacing: 0) {
            ZStack {
                Ellipse()
                    .fill(TermTheme.cardTop)
                    .overlay(Ellipse().stroke(color.opacity(0.45), lineWidth: 1.5))
                    .frame(width: 47, height: 45)
                HamImage(name: image, width: width)
                    .offset(y: 6)
            }
            .frame(width: 52, height: 52)
            Text(lab).font(.caption2)
                .foregroundStyle(Color(red: 0.66, green: 0.80, blue: 0.93))
                .padding(.top, 6)
        }
    }

    private var migrationPage: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Circle().fill(TermTheme.green).frame(width: 9, height: 9)
                    .shadow(color: TermTheme.green, radius: 4)
                Text("迁移备份").font(.headline).foregroundStyle(TermTheme.text)
            }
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
                    GradientOvalButton(
                        title: "导出迁移包文件",
                        disabled: passphrase.count < 12 || passphrase != passphrase2
                            || store.hosts.isEmpty) { doExport() }
                }
                .padding(.top, 10)
                if !exportText.isEmpty {
                    fieldLabel("迁移包文本（兜底，也可整段复制存到安全的地方）")
                    TextEditor(text: .constant(exportText))
                        .font(.caption2.monospaced())
                        .foregroundStyle(.white)
                        .scrollContentBackground(.hidden)
                        .frame(height: 90)
                        .padding(8)
                        .background(TermTheme.field,
                                    in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10)
                            .stroke(Color(red: 0.49, green: 0.83, blue: 0.99)
                                .opacity(0.25), lineWidth: 1))
                    miniOval("复制迁移包") {
                        UIPasteboard.general.string = exportText
                        message = "已复制迁移包"
                    }
                }
            } else {
                fieldLabel("粘贴迁移包")
                TextEditor(text: $pasteText)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.white)
                    .scrollContentBackground(.hidden)
                    .frame(height: 100)
                    .padding(8)
                    .background(TermTheme.field,
                                in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10)
                        .stroke(Color(red: 0.49, green: 0.83, blue: 0.99)
                            .opacity(0.25), lineWidth: 1))
                fieldLabel("备份口令")
                SecureField("", text: $passphrase,
                            prompt: Text("导出时设的口令").foregroundColor(TermTheme.sub))
                    .termField()
                HStack(spacing: 10) {
                    GradientOvalButton(
                        title: "导入（与现有合并）",
                        disabled: passphrase.isEmpty
                            || pasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || importing) { doPasteImport() }
                    miniOval("选择文件导入") { showImport = true }
                        .disabled(passphrase.isEmpty || importing)
                }
                .padding(.top, 10)
                if importing {
                    ProgressView(value: importProgress).tint(TermTheme.neon)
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
                    .foregroundStyle(Color(red: 0.42, green: 0.94, blue: 0.72))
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
    private func miniOval(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.subheadline)
            .foregroundStyle(Color(red: 0.86, green: 0.92, blue: 1.0))
            .padding(.horizontal, 18).padding(.vertical, 10)
            .background(TermTheme.cardTop, in: Ellipse())
            .overlay(Ellipse().stroke(
                Color(red: 0.49, green: 0.83, blue: 0.99).opacity(0.35),
                lineWidth: 1.5))
            .buttonStyle(.plain)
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
                            .foregroundStyle(Color(red: 0.04, green: 0.07, blue: 0.15))
                            .padding(.horizontal, 22).padding(.vertical, 7)
                            .background(TermTheme.gradient, in: Ellipse())
                            .opacity(canSave ? 1 : 0.45)
                    }
                    .disabled(!canSave)
                }
            }
        }
        .preferredColorScheme(.dark)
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
                    TextField("", value: $host.port, format: .number,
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
                    TextField("", value: $host.bw, format: .number,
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
                Button(showPassword ? "🙈 隐藏" : "👁 显示") {
                    showPassword.toggle()
                }
                .font(.subheadline)
                .foregroundStyle(Color(red: 0.86, green: 0.92, blue: 1.0))
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(TermTheme.cardTop, in: Ellipse())
                .overlay(Ellipse().stroke(
                    Color(red: 0.49, green: 0.83, blue: 0.99).opacity(0.35),
                    lineWidth: 1.5))
                .buttonStyle(.plain)
            }
            label("登录方式")
            HStack(spacing: 14) {
                OvalTab(title: "密码登录", selected: !host.useKey) {
                    host.useKey = false
                }
                OvalTab(title: "私钥登录（优先用钥，密码兜底）",
                        selected: host.useKey) { host.useKey = true }
            }
            if host.useKey {
                label("私钥（粘贴导入，或点下面在手机上生成；编辑时留空表示不改）")
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $secret)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.white)
                        .scrollContentBackground(.hidden)
                        .frame(height: 100)
                        .padding(8)
                        .background(TermTheme.field,
                                    in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10)
                            .stroke(Color(red: 0.49, green: 0.83, blue: 0.99)
                                .opacity(0.25), lineWidth: 1))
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
                    miniOval("🔑 生成新密钥") { generate() }
                    miniOval("查看公钥") { showPublic() }
                    miniOval("清除私钥", danger: true) {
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
                        .foregroundStyle(Color(red: 0.42, green: 0.94, blue: 0.72))
                        .textSelection(.enabled)
                    GradientOvalButton(title: "复制公钥") {
                        UIPasteboard.general.string = generatedPublic
                        formMessage = "已复制公钥"
                    }
                    .padding(.top, 6)
                }
            }
            if !host.fingerprint.isEmpty {
                label("主机指纹")
                Text(host.fingerprint).font(.caption2.monospaced())
                    .foregroundStyle(TermTheme.neon).textSelection(.enabled)
                miniOval("清除指纹记录", danger: true) {
                    host.fingerprint = ""
                    host.hostKeyRecord = ""
                }
                .padding(.top, 6)
            }
            commandsSection(proxy: proxy)
            Button { save() } label: {
                Text("保存").font(.headline)
                    .foregroundStyle(Color(red: 0.04, green: 0.07, blue: 0.15))
                    .frame(maxWidth: .infinity).padding(.vertical, 13)
                    .background(TermTheme.gradient, in: Capsule())
                    .shadow(color: TermTheme.cyan.opacity(0.35), radius: 8)
                    .opacity(canSave ? 1 : 0.45)
            }
            .buttonStyle(.plain)
            .disabled(!canSave)
            .padding(.top, 16)
            miniOval("取消") { dismiss() }
                .padding(.top, 8)
        }
        .padding(14)
        .termCard()
    }

    private func miniOval(_ title: String, danger: Bool = false,
                          action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.subheadline)
            .foregroundStyle(danger ? TermTheme.danger
                             : Color(red: 0.86, green: 0.92, blue: 1.0))
            .padding(.horizontal, 16).padding(.vertical, 9)
            .background(TermTheme.cardTop, in: Ellipse())
            .overlay(Ellipse().stroke(
                danger ? Color(red: 0.98, green: 0.44, blue: 0.52).opacity(0.55)
                       : Color(red: 0.49, green: 0.83, blue: 0.99).opacity(0.35),
                lineWidth: 1.5))
            .buttonStyle(.plain)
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
                        .background(TermTheme.field, in: Circle())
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
                .background(TermTheme.field.opacity(0.55),
                            in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16)
                    .stroke(TermTheme.neon.opacity(0.25), lineWidth: 1))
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
                HStack(spacing: 7) {
                    Image(systemName: "plus")
                    Text("加一个").font(.subheadline.bold())
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 30).padding(.vertical, 11)
                .background(TermTheme.cardTop, in: Ellipse())
                .overlay(Ellipse().stroke(TermTheme.neon, lineWidth: 1.4))
                .shadow(color: TermTheme.neon.opacity(0.45), radius: 7)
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

// MARK: - 终端页（顶栏/功能键条对齐 index.html）
struct SshTerminalView: View {
    let host: SshHost
    var initialCommand: String? = nil
    @StateObject private var session = SshSession()
    @Environment(\.scenePhase) private var scenePhase
    @State private var didSendInitial = false
    @State private var copied = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("\(host.name.isEmpty ? host.masked : host.name) · \(host.masked)")
                    .font(.subheadline.bold()).foregroundStyle(TermTheme.text)
                    .lineLimit(1)
                Spacer()
                Text(session.connected ? "已连接" : session.status)
                    .font(.caption2)
                    .foregroundStyle(session.connected
                                     ? Color(red: 0.55, green: 0.89, blue: 0.69)
                                     : Color(red: 1.0, green: 0.62, blue: 0.71))
                    .lineLimit(1)
                termAct(copied == "screen" ? "已复制" : "复制屏") {
                    let t = session.screenText(all: false)
                    if !t.isEmpty {
                        UIPasteboard.general.string = t
                        copied = "screen"
                    }
                }
                termAct(copied == "all" ? "已复制" : "复制全部") {
                    let t = session.screenText(all: true)
                    if !t.isEmpty {
                        UIPasteboard.general.string = t
                        copied = "all"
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
                        .foregroundStyle(Color(red: 1.0, green: 0.62, blue: 0.71))
                        .padding(.horizontal, 14).padding(.vertical, 7)
                        .background(Color(red: 0.09, green: 0.15, blue: 0.30),
                                    in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9)
                            .stroke(Color(red: 0.98, green: 0.44, blue: 0.52)
                                .opacity(0.55), lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(Color(red: 0.06, green: 0.11, blue: 0.23)) // #101c3a
            TerminalBridge(session: session)
                .background(Color(red: 0.027, green: 0.051, blue: 0.122))
            quickBar
            keyBar
        }
        .background(Color(red: 0.027, green: 0.051, blue: 0.122).ignoresSafeArea())
        .navigationTitle(host.name)
        .navigationBarTitleDisplayMode(.inline)
        .termNavBar()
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
            .foregroundStyle(Color(red: 0.91, green: 0.87, blue: 0.99))
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(Color(red: 0.09, green: 0.15, blue: 0.30),
                        in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9)
                .stroke(Color(red: 0.49, green: 0.83, blue: 0.99).opacity(0.35),
                        lineWidth: 1))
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
                        .background(TermTheme.cardTop, in: Ellipse())
                        .overlay(Ellipse().stroke(color.opacity(0.6), lineWidth: 1.1))
                    }
                    .buttonStyle(.plain)
                    .disabled(!session.connected)
                    .opacity(session.connected ? 1 : 0.45)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
        .background(Color(red: 0.05, green: 0.09, blue: 0.20)) // #0d1834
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
                            ? Color(red: 0.91, green: 0.55, blue: 0.69)
                            : Color(red: 0.09, green: 0.15, blue: 0.30),
                            in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8)
                    .stroke(Color(red: 0.49, green: 0.83, blue: 0.99).opacity(0.25),
                            lineWidth: 1))
                keyButton("↑") { session.send([0x1B, 0x5B, 0x41]) }
                keyButton("↓") { session.send([0x1B, 0x5B, 0x42]) }
                keyButton("←") { session.send([0x1B, 0x5B, 0x44]) }
                keyButton("→") { session.send([0x1B, 0x5B, 0x43]) }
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
        .background(Color(red: 0.05, green: 0.09, blue: 0.20)) // #0d1834
    }
    private func keyButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.caption.monospaced())
            .foregroundStyle(Color(red: 0.91, green: 0.87, blue: 0.99))
            .frame(minWidth: 44)
            .padding(.horizontal, 10).padding(.vertical, 9)
            .background(Color(red: 0.09, green: 0.15, blue: 0.30),
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .stroke(Color(red: 0.49, green: 0.83, blue: 0.99).opacity(0.25),
                        lineWidth: 1))
    }
}
