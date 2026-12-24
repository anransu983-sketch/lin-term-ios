import Foundation

// MARK: - 脚本清单、每个脚本选的 VPS、上次看到的状态

enum TermScript: Identifiable, Hashable {
    case tool(OneClickTool)
    case custom(CustomScript)

    static let builtin: [OneClickTool] = [.tq, .ecs, .ipq, .nq, .cf, .tune]

    var id: String {
        switch self {
        case .tool(let tool): return tool.rawValue
        case .custom(let script): return script.id
        }
    }
    var name: String {
        switch self {
        case .tool(.tq): return "TcpQuality"
        case .tool(.ecs): return "融合怪"
        case .tool(.ipq): return "IP 体检"
        case .tool(.nq): return "一键 NQ"
        case .tool(.cf): return "一键 CF"
        case .tool(.tune): return "调优"
        case .custom(let script): return script.name
        }
    }
    var purpose: String {
        switch self {
        case .tool(.tq): return "回程路由"
        case .tool(.ecs): return "综合体检"
        case .tool(.ipq): return "质量评分"
        case .tool(.nq): return "硬件质量"
        case .tool(.cf): return "自动出节点"
        case .tool(.tune): return "网络参数"
        case .custom: return "自己加的脚本"
        }
    }
    /// 大概要跑多久；自定义脚本不知道。
    var duration: String? {
        switch self {
        case .tool(.tq): return "通常十几分钟"
        case .tool(.ecs): return "约 7 分钟"
        case .tool(.ipq), .tool(.cf): return "约 2–3 分钟"
        case .tool(.nq): return "约 5–15 分钟"
        case .tool(.tune): return "三种方式"
        case .custom: return nil
        }
    }
    /// 调优要先选方式再确认，点大图标只打开页面，不直接跑。
    var needsChoice: Bool { self == .tool(.tune) }
    var icon: String {
        switch self {
        case .tool(.tq): return "ico-tq"
        case .tool(.ecs): return "ico-fuse"
        case .tool(.ipq): return "ico-ip"
        case .tool(.nq): return "ico-nq"
        case .tool(.cf): return "ico-cf"
        case .tool(.tune): return "ico-tune"
        case .custom(let script): return script.icon
        }
    }
    var hue: UInt32 {
        switch self {
        case .tool(.tq): return 0xF9A8D4
        case .tool(.ecs): return 0x6BF0B8
        case .tool(.ipq): return 0x7DD3FC
        case .tool(.nq): return 0xFDE68A
        case .tool(.cf): return 0x93C5FD
        case .tool(.tune): return 0x5EEAD4
        case .custom: return 0xC4B5FD
        }
    }
}

enum ScriptStatus: String, Codable {
    case running, done, failed, stopped
    var title: String {
        switch self {
        case .running: return "运行中"
        case .done: return "有结果"
        case .failed: return "没跑成"
        case .stopped: return "已停止"
        }
    }
}

final class ScriptStore: ObservableObject {
    static let shared = ScriptStore()
    private static let customKey = "linterm.customScripts"
    private static let choiceKey = "linterm.scriptHosts"
    private static let statusKey = "linterm.scriptStatus"

    @Published private(set) var customs: [CustomScript] {
        didSet { Self.save(customs, Self.customKey) }
    }
    @Published private var choice: [String: String] {
        didSet { Self.save(choice, Self.choiceKey) }
    }
    /// 键见 key(_:_:)。只是上次看到的状态，打开结果页会重新读。
    @Published private(set) var statuses: [String: ScriptStatus] {
        didSet { Self.save(statuses, Self.statusKey) }
    }

    private init() {
        customs = Self.load(Self.customKey) ?? []
        choice = Self.load(Self.choiceKey) ?? [:]
        statuses = Self.load(Self.statusKey) ?? [:]
    }
    private static func load<T: Decodable>(_ key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
    private static func save<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    var scripts: [TermScript] {
        TermScript.builtin.map(TermScript.tool) + customs.map(TermScript.custom)
    }

    /// 这个脚本选的 VPS；没选过或那台已删除时用第一台。
    func host(for script: TermScript, in hosts: [SshHost]) -> SshHost? {
        hosts.first { $0.id == choice[script.id] } ?? hosts.first
    }
    func choose(_ host: SshHost, for script: TermScript) { choice[script.id] = host.id }

    static func key(_ script: TermScript, _ host: SshHost) -> String { "\(host.id)/\(script.id)" }
    func status(_ script: TermScript, on host: SshHost) -> ScriptStatus? {
        statuses[Self.key(script, host)]
    }
    func setStatus(_ status: ScriptStatus?, _ script: TermScript, on host: SshHost) {
        let key = Self.key(script, host)
        if statuses[key] != status { statuses[key] = status }
    }

    func save(_ script: CustomScript) {
        if let i = customs.firstIndex(where: { $0.id == script.id }) {
            customs[i] = script
        } else {
            customs.append(script)
        }
    }
    func delete(_ script: CustomScript) {
        customs.removeAll { $0.id == script.id }
        choice[script.id] = nil
        statuses = statuses.filter { !$0.key.hasSuffix("/" + script.id) }
    }
    func forget(_ host: SshHost) {
        choice = choice.filter { $0.value != host.id }
        statuses = statuses.filter { !$0.key.hasPrefix(host.id + "/") }
    }
}

// MARK: - 指纹确认（同时跑几个脚本时排队，一次只问一个）

@MainActor
final class FingerprintPrompter: ObservableObject {
    static let shared = FingerprintPrompter()
    struct Request: Identifiable {
        let id = UUID()
        let hostName: String
        let fingerprint: String
        let mismatch: Bool
        fileprivate let answer: CheckedContinuation<Bool, Never>
    }
    @Published private(set) var current: Request?
    private var queue: [Request] = []

    func ask(host: SshHost, fingerprint: String, mismatch: Bool) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.append(Request(hostName: host.displayName, fingerprint: fingerprint,
                                 mismatch: mismatch, answer: continuation))
            if current == nil { current = queue.removeFirst() }
        }
    }
    func answer(_ trust: Bool) {
        guard let request = current else { return }
        current = nil
        request.answer.resume(returning: trust)
        // 等上一个弹窗收起再弹下一个。
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            if current == nil, !queue.isEmpty { current = queue.removeFirst() }
        }
    }
}

// MARK: - 运行

/// 脚本在服务器上脱离会话运行，这里负责启动、停止和轮询。
/// 离开结果页后继续跟进，脚本页的状态才会自己更新。
@MainActor
final class ScriptRunner: ObservableObject {
    static let shared = ScriptRunner()

    struct Job {
        var state = OneClickState()
        var message = "正在读取状态…"
        var busy = false
        /// 大于 0 表示正在倒数，到 0 才启动。
        var countdown = 0
    }
    @Published private(set) var jobs: [String: Job] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]
    /// 每次新操作加一；旧任务晚到的结果据此丢弃。
    private var epochs: [String: Int] = [:]
    private var viewing: Set<String> = []
    private let store = ScriptStore.shared

    func job(_ script: TermScript, on host: SshHost) -> Job {
        jobs[ScriptStore.key(script, host)] ?? Job()
    }

    // MARK: 页面进出

    func opened(_ script: TermScript, on host: SshHost) {
        viewing.insert(ScriptStore.key(script, host))
    }
    func closed(_ script: TermScript, on host: SshHost) {
        viewing.remove(ScriptStore.key(script, host))
        cancelCountdown(script, on: host)
    }
    /// 回到脚本页或回到前台时，继续跟进还在跑的脚本。
    func resume() {
        for host in SshHostStore.shared.hosts {
            for script in store.scripts
            where store.status(script, on: host) == .running {
                let key = ScriptStore.key(script, host)
                if tasks[key] == nil { refresh(script, on: host) }
            }
        }
    }

    // MARK: 操作

    func start(_ script: TermScript, on host: SshHost, mode: String = "") {
        let key = ScriptStore.key(script, host)
        guard !job(script, on: host).busy else { return }
        begin(key) { epoch in
            self.jobs[key] = Job(message: "正在启动…", busy: true)
            // 一键 CF 会改 DNS、证书和节点配置，留 3 秒反悔。
            if script == .tool(.cf) {
                for left in stride(from: 3, to: 0, by: -1) {
                    self.jobs[key]?.countdown = left
                    self.jobs[key]?.message = "\(left) 秒后开始，会改 DNS、证书和节点配置"
                    try? await Task.sleep(for: .seconds(1))
                    guard self.epochs[key] == epoch else { return }
                }
                self.jobs[key]?.countdown = 0
                self.jobs[key]?.message = "正在启动…"
            }
            do {
                let reply = try await self.exec(self.startCommand(script, host, mode),
                                                on: host, timeout: 90)
                guard self.epochs[key] == epoch else { return }
                self.jobs[key]?.busy = false
                if reply.contains("STARTED") || reply.contains("ALREADY") {
                    self.jobs[key]?.state.running = true
                    self.jobs[key]?.message = reply.contains("STARTED")
                        ? self.startedText(script, host, mode) : "已经在跑了，看下面进度"
                    self.store.setStatus(.running, script, on: host)
                    try? await Task.sleep(for: .seconds(2))
                    await self.follow(script, host, key, epoch)
                } else {
                    self.jobs[key]?.message = Self.startFailure(reply)
                    self.store.setStatus(.failed, script, on: host)
                }
            } catch {
                guard self.epochs[key] == epoch else { return }
                self.jobs[key]?.busy = false
                self.jobs[key]?.message = "启动失败：\(error.localizedDescription)"
            }
        }
    }

    func cancelCountdown(_ script: TermScript, on host: SshHost) {
        let key = ScriptStore.key(script, host)
        guard job(script, on: host).countdown > 0 else { return }
        begin(key) { _ in
            self.jobs[key] = Job(message: "已取消，没有开始跑。")
        }
    }

    func refresh(_ script: TermScript, on host: SshHost) {
        let key = ScriptStore.key(script, host)
        guard !job(script, on: host).busy else { return }
        begin(key) { epoch in
            if self.jobs[key] == nil { self.jobs[key] = Job() }
            await self.follow(script, host, key, epoch)
        }
    }

    func stop(_ script: TermScript, on host: SshHost) {
        let key = ScriptStore.key(script, host)
        guard !job(script, on: host).busy else { return }
        begin(key) { epoch in
            self.jobs[key]?.busy = true
            self.jobs[key]?.message = "正在停止…"
            do {
                let command: String
                switch script {
                case .tool(let tool): command = OneClickEngine.killCmd(tool)
                case .custom(let custom): command = OneClickEngine.killCmd(custom)
                }
                let reply = try await self.exec(command, on: host, timeout: 30)
                guard self.epochs[key] == epoch else { return }
                self.jobs[key]?.busy = false
                if reply.contains("KILLED") {
                    self.store.setStatus(.stopped, script, on: host)
                }
                try? await Task.sleep(for: .seconds(1))
                await self.follow(script, host, key, epoch)
            } catch {
                guard self.epochs[key] == epoch else { return }
                self.jobs[key]?.busy = false
                self.jobs[key]?.message = "停止失败：\(error.localizedDescription)"
            }
        }
    }

    func rollback(on host: SshHost) {
        let script = TermScript.tool(.tune)
        let key = ScriptStore.key(script, host)
        guard !job(script, on: host).busy else { return }
        begin(key) { epoch in
            self.jobs[key]?.busy = true
            do {
                let reply = try await self.exec(OneClickEngine.rollbackCmd(), on: host, timeout: 60)
                guard self.epochs[key] == epoch else { return }
                self.jobs[key]?.busy = false
                if reply.contains("BUSY") {
                    self.jobs[key]?.message = "有任务在执行中，等它结束再回滚。"
                } else if reply.contains("NOSCRIPT") {
                    self.jobs[key]?.message = "这台还没下载过调优脚本，无需回滚。"
                } else if reply.contains("STARTED") {
                    self.jobs[key]?.state.running = true
                    self.jobs[key]?.message = "回滚已启动…"
                    self.store.setStatus(.running, script, on: host)
                    try? await Task.sleep(for: .seconds(2))
                    await self.follow(script, host, key, epoch)
                } else {
                    self.jobs[key]?.message = Self.startFailure(reply)
                }
            } catch {
                guard self.epochs[key] == epoch else { return }
                self.jobs[key]?.busy = false
                self.jobs[key]?.message = "回滚失败：\(error.localizedDescription)"
            }
        }
    }

    // MARK: 内部

    private func begin(_ key: String, _ body: @escaping @MainActor (Int) async -> Void) {
        let epoch = (epochs[key] ?? 0) + 1
        epochs[key] = epoch
        tasks[key]?.cancel()
        tasks[key] = Task {
            await body(epoch)
            if self.epochs[key] == epoch { self.tasks[key] = nil }
        }
    }

    private func exec(_ command: String, on host: SshHost, timeout: Int) async throws -> String {
        // 编辑过服务器后，用最新的那份。
        let latest = SshHostStore.shared.hosts.first { $0.id == host.id } ?? host
        return try await SshExec.run(host: latest, command: command, timeoutSec: timeout) {
            fingerprint, mismatch in
            await FingerprintPrompter.shared.ask(host: latest, fingerprint: fingerprint,
                                                 mismatch: mismatch)
        }
    }

    /// 读一次状态；还在跑就接着读，直到结束。看着结果页时 5 秒一次，离开后 20 秒一次。
    private func follow(_ script: TermScript, _ host: SshHost, _ key: String, _ epoch: Int) async {
        var failures = 0
        while !Task.isCancelled {
            do {
                let command: String
                switch script {
                case .tool(let tool): command = OneClickEngine.stateCmd(tool)
                case .custom(let custom): command = OneClickEngine.stateCmd(custom)
                }
                let reply = try await exec(command, on: host, timeout: 30)
                guard epochs[key] == epoch else { return }
                failures = 0
                let state: OneClickState
                switch script {
                case .tool(let tool): state = OneClickEngine.parse(tool, reply)
                case .custom(let custom): state = OneClickEngine.parse(custom, reply)
                }
                apply(state, script, host, key)
                if !state.running { return }
            } catch {
                guard epochs[key] == epoch else { return }
                failures += 1
                jobs[key]?.message = "读取失败：\(error.localizedDescription)"
                if failures >= 5 || jobs[key]?.state.running != true { return }
            }
            // 分段睡，打开结果页时能马上加快。
            var waited = 0
            while waited < (viewing.contains(key) ? 5 : 20) {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                waited += 1
            }
        }
    }

    private func apply(_ state: OneClickState, _ script: TermScript, _ host: SshHost, _ key: String) {
        let before = store.status(script, on: host)
        let hasOutput = !state.tail.isEmpty || !state.url.isEmpty || !state.subUrl.isEmpty
        let status: ScriptStatus?
        let message: String
        if state.running {
            status = .running
            message = runningText(script)
        } else if state.needsToken {
            status = .failed
            message = Self.needsTokenText
        } else if before == .stopped {
            status = .stopped
            message = "已停止。"
        } else if case .custom = script {
            if let code = state.exitCode {
                status = code == 0 ? .done : .failed
                message = code == 0 ? (hasOutput ? "已跑完，输出在下面。" : "已跑完，没有输出。")
                    : "已结束，但有命令出错（退出码 \(code)）。"
            } else if hasOutput {
                status = .stopped
                message = "中途断了，没有跑完。"
            } else {
                status = nil
                message = "还没有在这台上跑过，或上次的日志已被清理。"
            }
        } else if case .tool(let tool) = script {
            status = hasOutput ? .done : nil
            message = !hasOutput ? tool.idleText
                : (state.url.isEmpty ? tool.doneText : tool.doneUrlText)
        } else {
            return
        }
        jobs[key]?.state = state
        jobs[key]?.message = message
        store.setStatus(status, script, on: host)
    }

    private func startCommand(_ script: TermScript, _ host: SshHost, _ mode: String) -> String {
        switch script {
        case .tool(let tool): return OneClickEngine.startCmd(tool, bw: host.bw, mode: mode)
        case .custom(let custom): return OneClickEngine.startCmd(custom)
        }
    }
    private func runningText(_ script: TermScript) -> String {
        if case .tool(let tool) = script { return tool.runningText }
        return "⏳ 运行中…"
    }
    private func startedText(_ script: TermScript, _ host: SshHost, _ mode: String) -> String {
        guard script == .tool(.tune) else { return runningText(script) }
        return mode == "full"
            ? "已启动完整版调优（\(host.bw)Mbps 档）：基础→sweep→整形，约十几分钟，页面会自动刷新进度…"
            : "已按 \(host.bw)Mbps 启动调优，约 1 分钟…"
    }
    private static let needsTokenText = "这台机上还没有 /root/.cf.ini（Cloudflare API token）。先在终端里把 token 写进 /root/.cf.ini（600 权限），再点开始。token 不要发到聊天里。"

    private static func startFailure(_ reply: String) -> String {
        if reply.contains("NEEDTOKEN") { return needsTokenText }
        if reply.contains("BADSHA") { return "⛔ 脚本哈希对不上，已停手不跑（下载可能被劫持/损坏）。" }
        if reply.contains("DOWNLOADFAIL") {
            return "脚本下载失败（服务器连不上下载源或文件校验不过），没有启动。可以再点一次。"
        }
        if reply.contains("WRITEFAIL") { return "脚本写不到服务器上（可能磁盘满了），没有启动。" }
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        return "启动命令没有生效（服务器回话：\(text.isEmpty ? "空" : text)）。可以再点一次。"
    }
}
