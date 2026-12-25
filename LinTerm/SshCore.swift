import Foundation

// Rust 内核（core/）与 App 之间的转接：钥匙串、信任记录和 SshHost 留在 Swift，
// 连接、认证、私钥和迁移包的实现都在 Rust。CoreError、SshLogin 等类型由 UniFFI 生成。

// MARK: - 错误文案

enum SshCoreText {
    /// 逐条说明；登录时每种认证方式一条。
    static func lines(_ error: Error) -> [String] {
        switch error {
        case CoreError.Failed(let message):
            return message.components(separatedBy: "\n")
        case CoreError.HostKeyRejected:
            return ["主机指纹未被信任，已在认证前断开"]
        case CoreError.Cancelled:
            return ["已取消"]
        default:
            return [error.localizedDescription]
        }
    }

    /// UniFFI 给 CoreError 生成的 localizedDescription 是调试格式，交给界面前先换成说明文字。
    static func displayable(_ error: Error) -> Error {
        failure(lines(error).joined(separator: "；"))
    }

    static func failure(_ message: String) -> Error {
        NSError(domain: "ssh", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

// MARK: - 主机指纹

/// 指纹校验发生在认证之前；返回 false 时内核直接断开，凭据不会发出。
final class SshHostKeyVerifier: HostKeyVerifier {
    private let host: SshHost
    private let confirm: @MainActor (String, Bool) async -> Bool

    /// confirm(指纹, 是否与记录不一致)：弹窗问用户是否信任。
    init(host: SshHost, confirm: @escaping @MainActor (String, Bool) async -> Bool) {
        self.host = host
        self.confirm = confirm
    }

    func verify(fingerprint: String, hostKey: String) async -> Bool {
        await SshAuth.tofu(host: host, fp: fingerprint, blob: hostKey, confirm: confirm)
    }
}

// MARK: - 认证（终端与一键 exec 共用同一套 TOFU + 凭据）

enum SshAuth {
    /// 从钥匙串取出这台服务器的登录信息。
    @MainActor
    static func login(host: SshHost) throws -> SshLogin {
        guard let address = Keychain.get(host.addrKey), !address.isEmpty else {
            throw SshCoreText.failure("缺少服务器地址，请编辑服务器补全")
        }
        guard let port = UInt16(exactly: host.port), port > 0 else {
            throw SshCoreText.failure("端口无效，请编辑服务器修正")
        }
        let secret = Keychain.get(host.secretKey) ?? ""
        let password = Keychain.get(host.passwordKey) ?? ""
        let current = SshHostStore.shared.hosts.first(where: { $0.id == host.id }) ?? host
        return SshLogin(
            address: address, port: port, username: host.user,
            useKey: host.useKey,
            privateKey: host.useKey ? secret : "",
            keyPassphrase: Keychain.get(host.keyPassKey) ?? "",
            // 旧存档的密码存在 secretKey 里。
            password: password.isEmpty && !host.useKey ? secret : password,
            knownHostKey: current.hostKeyRecord)
    }

    /// 编辑页“查看公钥”。
    static func extractPublicKeyLine(pem: String, keyPass: String) -> String? {
        try? publicKeyLine(privateKey: pem, passphrase: keyPass)
    }

    /// TOFU：已记录且一致直接放行；首次或变化时经 confirm 确认，
    /// 信任后把指纹+完整公钥记录落盘再放行（认证前）。
    @MainActor
    static func tofu(host: SshHost, fp: String, blob: String,
                     confirm: @MainActor (String, Bool) async -> Bool) async -> Bool {
        let current = SshHostStore.shared.hosts.first(where: { $0.id == host.id }) ?? host
        if !current.fingerprint.isEmpty && current.fingerprint == fp {
            if current.hostKeyRecord.isEmpty && !blob.isEmpty {
                updateRecord(hostId: host.id, fp: fp, blob: blob)
            }
            return true
        }
        let mismatch = !current.fingerprint.isEmpty
        guard await confirm(fp, mismatch) else { return false }
        updateRecord(hostId: host.id, fp: fp, blob: blob)
        return true
    }

    @MainActor
    static func updateRecord(hostId: String, fp: String, blob: String) {
        if let i = SshHostStore.shared.hosts.firstIndex(where: { $0.id == hostId }) {
            SshHostStore.shared.hosts[i].fingerprint = fp
            if !blob.isEmpty {
                SshHostStore.shared.hosts[i].hostKeyRecord = blob
            }
        }
    }
}

// MARK: - 迁移备份（口令加密，与梦盒 sshtty 互通）

typealias SshImportCancel = CancelToken

private final class ImportProgressForwarder: ImportProgress {
    private let handler: @Sendable (Double, String) -> Void
    init(_ handler: @escaping @Sendable (Double, String) -> Void) { self.handler = handler }
    func report(fraction: Double, text: String) { handler(fraction, text) }
}

enum SshMigration {
    struct ImportedHost: Sendable {
        var host: SshHost
        var address: String
        var secret: String
        var keyPassphrase: String
        var password: String = ""
    }

    static func exportData(passphrase: String) throws -> Data {
        let servers = SshHostStore.shared.hosts.map { h in
            let secret = Keychain.get(h.secretKey) ?? ""
            return BackupServer(
                id: h.id, name: h.name,
                address: Keychain.get(h.addrKey) ?? "",
                port: UInt16(clamping: h.port), user: h.user,
                bandwidth: Int64(h.bw), useKey: h.useKey,
                password: Keychain.get(h.passwordKey)
                    ?? (h.useKey && secret.contains("PRIVATE KEY") ? "" : secret),
                privateKey: h.useKey ? secret : "",
                keyPassphrase: Keychain.get(h.keyPassKey) ?? "",
                fingerprint: h.fingerprint, hostKey: h.hostKeyRecord,
                commands: nil)
        }
        do {
            return try exportBackup(servers: servers, passphrase: passphrase)
        } catch {
            throw SshCoreText.displayable(error)
        }
    }

    /// 耗时，须在后台线程调用。
    static func importData(_ data: Data, passphrase: String,
                           progress: @escaping @Sendable (Double, String) -> Void = { _, _ in },
                           cancel: SshImportCancel? = nil) throws -> [ImportedHost] {
        let servers: [BackupServer]
        do {
            servers = try importBackup(
                data: data, passphrase: passphrase,
                progress: ImportProgressForwarder(progress),
                cancel: cancel ?? CancelToken())
        } catch {
            throw SshCoreText.displayable(error)
        }
        return servers.map { s in
            let commands = s.commands?.map {
                SshQuickCommand(id: $0.id, title: $0.title, command: $0.command)
            }
            return ImportedHost(
                host: SshHost(
                    id: s.id.isEmpty ? UUID().uuidString : s.id,
                    name: s.name, user: s.user, port: Int(s.port), useKey: s.useKey,
                    fingerprint: s.fingerprint, hostKeyRecord: s.hostKey,
                    bw: Int(s.bandwidth), commands: commands ?? SshQuickCommand.defaults),
                address: s.address,
                secret: s.useKey ? s.privateKey : s.password,
                keyPassphrase: s.keyPassphrase, password: s.password)
        }
    }
}
