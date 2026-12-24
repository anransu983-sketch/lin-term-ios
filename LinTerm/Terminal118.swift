import Foundation
import SwiftUI
import UIKit
import Crypto
import CommonCrypto
import Citadel
import NIOCore
import NIOSSH
import SwiftTerm
import UniformTypeIdentifiers
import Security

// MARK: - SSH 终端（1.0.0 起从琳拆为独立 App「琳终端」，功能与 0.10.22 琳内终端一致）
// 服务器卡片点选直连、IP/端口全隐藏只剩 user@***、密码/私钥
// 存 Keychain、插件内生成 ed25519 密钥对、主机指纹校验在认证
// 之前（NIOSSH validateHostKey 先于 user auth）、口令加密迁移
// 备份、一键命令按钮可自定义。渲染 SwiftTerm (MIT)，SSH
// Citadel/NIOSSH (MIT/Apache)。1.1.0 起按梦盒 sshtty v22 源码对齐：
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

// MARK: - 指纹 (validateHostKey 在认证前调用)
struct SshHostKeyRejected: Error {}

final class FingerprintValidator: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    /// (SHA256 指纹, 完整公钥 wire blob base64) -> 是否信任。认证前调用。
    var onFingerprint: ((String, String) async -> Bool)?
    private(set) var rejected = false
    func validateHostKey(hostKey: NIOSSHPublicKey,
                         validationCompletePromise: EventLoopPromise<Void>) {
        let (fp, blob) = Self.fingerprintAndBlob(of: hostKey)
        guard let onFingerprint else {
            rejected = true
            validationCompletePromise.fail(SshHostKeyRejected())
            return
        }
        Task {
            if await onFingerprint(fp, blob) {
                validationCompletePromise.succeed(())
            } else {
                rejected = true
                validationCompletePromise.fail(SshHostKeyRejected())
            }
        }
    }
    /// 使用 NIOSSH 内置 OpenSSH 公钥序列化取 wire blob 算 SHA256 指纹，
    /// 与 ssh-keygen -lf 及梦盒 SshTermPackEntry.sha256Fp 逐字节一致（支持 ed25519/ecdsa/rsa）。
    /// blob 即梦盒 hostKeys 存的完整公钥记录。
    static func fingerprintAndBlob(of key: NIOSSHPublicKey) -> (String, String) {
        let line = String(openSSHPublicKey: key)
        let parts = line.split(separator: " ")
        if parts.count >= 2, let wire = Data(base64Encoded: String(parts[1])) {
            let digest = SHA256.hash(data: wire)
            let fp = "SHA256:" + Data(digest).base64EncodedString()
                .trimmingCharacters(in: CharacterSet(charactersIn: "="))
            return (fp, wire.base64EncodedString())
        }
        let digest = SHA256.hash(data: Data(line.utf8))
        let fp = "SHA256:" + Data(digest).base64EncodedString()
            .trimmingCharacters(in: CharacterSet(charactersIn: "="))
        return (fp, "")
    }
    static func fingerprint(of key: NIOSSHPublicKey) -> String {
        fingerprintAndBlob(of: key).0
    }
}

// MARK: - 认证（终端与一键 exec 共用同一套 TOFU + 凭据）
enum SshAuth {
    /// 认证尝试顺序：私钥模式优先用钥、密码兜底（梦盒 authMode=key 语义）；
    /// 密码模式只用密码。旧存档密码存在 secretKey 里，一并兼容。
    static func attempts(host: SshHost) throws -> [SshAuthAttempt] {
        let secret = Keychain.get(host.secretKey) ?? ""
        let password = Keychain.get(host.passwordKey) ?? ""
        let keyPass = Keychain.get(host.keyPassKey) ?? ""
        var out: [SshAuthAttempt] = []
        if host.useKey {
            if !secret.isEmpty {
                out += try keyAttempts(host: host, pem: secret, keyPass: keyPass)
            }
            let pw = !password.isEmpty ? password
                : (secret.contains("PRIVATE KEY") ? "" : secret)
            if !pw.isEmpty {
                out.append(SshAuthAttempt(
                    label: "密码", method: .passwordBased(username: host.user, password: pw)))
            }
        } else {
            let pw = !password.isEmpty ? password : secret
            if !pw.isEmpty {
                out.append(SshAuthAttempt(
                    label: "密码", method: .passwordBased(username: host.user, password: pw)))
            }
        }
        guard !out.isEmpty else {
            throw NSError(domain: "ssh", code: 24, userInfo: [
                NSLocalizedDescriptionKey: "缺少凭据，请编辑服务器补全密码或私钥"])
        }
        return out
    }

    static func keyAttempts(host: SshHost, pem: String,
                            keyPass: String) throws -> [SshAuthAttempt] {
        func ed25519(_ key: Curve25519.Signing.PrivateKey) -> [SshAuthAttempt] {
            [SshAuthAttempt(label: "Ed25519 私钥",
                            method: .ed25519(username: host.user, privateKey: key))]
        }
        func p256(_ key: P256.Signing.PrivateKey) -> [SshAuthAttempt] {
            [SshAuthAttempt(label: "ECDSA P-256 私钥",
                            method: .p256(username: host.user, privateKey: key))]
        }
        func p384(_ key: P384.Signing.PrivateKey) -> [SshAuthAttempt] {
            [SshAuthAttempt(label: "ECDSA P-384 私钥",
                            method: .p384(username: host.user, privateKey: key))]
        }
        func p521(_ key: P521.Signing.PrivateKey) -> [SshAuthAttempt] {
            [SshAuthAttempt(label: "ECDSA P-521 私钥",
                            method: .p521(username: host.user, privateKey: key))]
        }
        guard let block = extractPemBlock(from: pem) else {
            throw NSError(domain: "ssh", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "私钥格式不支持（未找到有效的 -----BEGIN ... PRIVATE KEY----- 块）"])
        }
        let decKey = keyPass.isEmpty ? nil : Data(keyPass.utf8)

        // 1. OpenSSH 格式（Ed25519 / RSA / ECDSA，支持加密与非加密）
        if block.label == "OPENSSH PRIVATE KEY" {
            let cleanOpenSSH = "-----BEGIN OPENSSH PRIVATE KEY-----\n\(block.base64)\n-----END OPENSSH PRIVATE KEY-----"
            if let key = try? Curve25519.Signing.PrivateKey(
                sshEd25519: cleanOpenSSH, decryptionKey: decKey) {
                return ed25519(key)
            }
            switch try? OpenSshPrivateKey.parse(pem: cleanOpenSSH, passphrase: decKey) {
            case .rsa:
                if let rsa = try? RsaLogin.attempts(username: host.user,
                                                    openSshPem: cleanOpenSSH,
                                                    passphrase: decKey) {
                    return rsa
                }
            case .p256(let key): return p256(key)
            case .p384(let key): return p384(key)
            case .p521(let key): return p521(key)
            case nil: break
            }
            throw NSError(domain: "ssh", code: 2, userInfo: [
                NSLocalizedDescriptionKey: decKey == nil
                    ? "私钥解析失败（若私钥带口令请补填私钥口令，或确认是 Ed25519/RSA/ECDSA）"
                    : "私钥解析失败（私钥口令不对或算法不支持）"])
        }

        guard let rawDer = Data(base64Encoded: block.base64) else {
            throw NSError(domain: "ssh", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "私钥 Base64 内容损坏，请重新粘贴或导入"])
        }

        let der: Data
        if let dekInfo = block.dekInfo {
            guard !keyPass.isEmpty else {
                throw NSError(domain: "ssh", code: 4, userInfo: [
                    NSLocalizedDescriptionKey: "私钥已加密，请在编辑服务器里填写私钥口令"])
            }
            der = try decryptLegacyPem(rawDer, dekInfo: dekInfo, passphrase: keyPass)
        } else {
            der = rawDer
        }

        // 2. 传统 PKCS#1 RSA（-----BEGIN RSA PRIVATE KEY-----，梦盒 JSch 兜底与 ssh-keygen -m PEM 产物）
        if block.label == "RSA PRIVATE KEY" {
            do {
                let openssh = try pkcs1RsaDerToOpenSSH(der)
                return try RsaLogin.attempts(username: host.user, openSshPem: openssh,
                                             passphrase: nil)
            } catch {
                throw NSError(domain: "ssh", code: 5, userInfo: [
                    NSLocalizedDescriptionKey: block.dekInfo != nil
                        ? "RSA 私钥解析失败（私钥口令可能不对）"
                        : "RSA 私钥（PKCS#1）解析失败，请确认私钥完整"])
            }
        }

        // 3. PKCS#8（-----BEGIN PRIVATE KEY-----：支持 Ed25519 / RSA / ECDSA P-256/384/521）
        if block.label == "PRIVATE KEY" {
            let cleanPem = "-----BEGIN PRIVATE KEY-----\n\(der.base64EncodedString())\n-----END PRIVATE KEY-----"
            if let key = try? P256.Signing.PrivateKey(pemRepresentation: cleanPem) {
                return p256(key)
            }
            if let key = try? P384.Signing.PrivateKey(pemRepresentation: cleanPem) {
                return p384(key)
            }
            if let key = try? P521.Signing.PrivateKey(pemRepresentation: cleanPem) {
                return p521(key)
            }
            if let attempts = try? parsePkcs8Der(der, username: host.user) {
                return attempts
            }
            throw NSError(domain: "ssh", code: 6, userInfo: [
                NSLocalizedDescriptionKey: "PKCS#8 私钥解析失败（仅支持 Ed25519 / RSA / ECDSA）"])
        }

        // 4. SEC1 ECDSA（-----BEGIN EC PRIVATE KEY-----）
        if block.label == "EC PRIVATE KEY" {
            let cleanPem = "-----BEGIN EC PRIVATE KEY-----\n\(der.base64EncodedString())\n-----END EC PRIVATE KEY-----"
            if let key = try? P256.Signing.PrivateKey(pemRepresentation: cleanPem) {
                return p256(key)
            }
            if let key = try? P384.Signing.PrivateKey(pemRepresentation: cleanPem) {
                return p384(key)
            }
            if let key = try? P521.Signing.PrivateKey(pemRepresentation: cleanPem) {
                return p521(key)
            }
            throw NSError(domain: "ssh", code: 7, userInfo: [
                NSLocalizedDescriptionKey: "ECDSA 私钥解析失败（口令不对或曲线不支持）"])
        }

        if block.label == "ENCRYPTED PRIVATE KEY" {
            throw NSError(domain: "ssh", code: 8, userInfo: [
                NSLocalizedDescriptionKey: "暂不支持加密的 PKCS#8（ENCRYPTED PRIVATE KEY），请改用 OpenSSH 或无口令 PEM 格式"])
        }

        throw NSError(domain: "ssh", code: 9, userInfo: [
            NSLocalizedDescriptionKey: "私钥格式不支持（\(block.label)）"])
    }

    /// 提取公钥行（用于编辑页“查看公钥”，兼容 OpenSSH Ed25519/RSA、PKCS#1 RSA、PKCS#8 Ed25519/RSA）。
    static func extractPublicKeyLine(pem: String, keyPass: String) -> String? {
        guard let block = extractPemBlock(from: pem) else { return nil }
        let decKey = keyPass.isEmpty ? nil : Data(keyPass.utf8)
        if block.label == "OPENSSH PRIVATE KEY" {
            let cleanOpenSSH = "-----BEGIN OPENSSH PRIVATE KEY-----\n\(block.base64)\n-----END OPENSSH PRIVATE KEY-----"
            if let key = try? Curve25519.Signing.PrivateKey(sshEd25519: cleanOpenSSH, decryptionKey: decKey) {
                return ed25519PublicLine(key.publicKey.rawRepresentation)
            }
            if let key = try? Insecure.RSA.PrivateKey(sshRsa: cleanOpenSSH, decryptionKey: decKey),
               let rsaPub = key.publicKey as? Insecure.RSA.PublicKey {
                return rsaPublicLine(rawKeyPayload: rsaPub.rawRepresentation)
            }
            return nil
        }
        guard let rawDer = Data(base64Encoded: block.base64) else { return nil }
        let der: Data
        if let dekInfo = block.dekInfo {
            guard !keyPass.isEmpty,
                  let decrypted = try? decryptLegacyPem(rawDer, dekInfo: dekInfo, passphrase: keyPass)
            else { return nil }
            der = decrypted
        } else {
            der = rawDer
        }
        if block.label == "RSA PRIVATE KEY",
           let openssh = try? pkcs1RsaDerToOpenSSH(der),
           let key = try? Insecure.RSA.PrivateKey(sshRsa: openssh, decryptionKey: nil),
           let rsaPub = key.publicKey as? Insecure.RSA.PublicKey {
            return rsaPublicLine(rawKeyPayload: rsaPub.rawRepresentation)
        }
        if block.label == "PRIVATE KEY" {
            var top = DerReader(bytes: Array(der))
            guard var seq = try? top.readSequence(),
                  (try? seq.readInteger()) != nil,
                  var alg = try? seq.readSequence(),
                  let oid = try? alg.readOid(),
                  let octets = try? seq.readOctetString() else { return nil }
            if oid == [0x2B, 0x65, 0x70] {
                var inner = DerReader(bytes: Array(octets))
                if let seed = try? inner.readOctetString(),
                   let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: seed) {
                    return ed25519PublicLine(key.publicKey.rawRepresentation)
                }
            } else if oid == [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01],
                      let openssh = try? pkcs1RsaDerToOpenSSH(octets),
                      let key = try? Insecure.RSA.PrivateKey(sshRsa: openssh, decryptionKey: nil),
                      let rsaPub = key.publicKey as? Insecure.RSA.PublicKey {
                return rsaPublicLine(rawKeyPayload: rsaPub.rawRepresentation)
            }
        }
        return nil
    }

    private static func ed25519PublicLine(_ raw: Data) -> String {
        var wire = Data()
        appendSshString(&wire, Data("ssh-ed25519".utf8))
        appendSshString(&wire, raw)
        return "ssh-ed25519 \(wire.base64EncodedString()) lin-ios"
    }

    private static func rsaPublicLine(rawKeyPayload: Data) -> String {
        var wire = Data()
        appendSshString(&wire, Data("ssh-rsa".utf8))
        wire.append(rawKeyPayload)
        return "ssh-rsa \(wire.base64EncodedString()) lin-ios"
    }

    private struct PemBlock {
        let label: String
        let base64: String
        let dekInfo: String?
    }

    private static func extractPemBlock(from raw: String) -> PemBlock? {
        let text = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = text.components(separatedBy: "\n")
        var label: String?
        var bodyLines: [String] = []
        var dekInfo: String?
        var inBody = false
        for line in lines {
            let t = line.trimmingCharacters(in: .whitespaces)
            if !inBody {
                if t.hasPrefix("-----BEGIN ") && t.hasSuffix("-----") {
                    let start = t.index(t.startIndex, offsetBy: 11)
                    let end = t.index(t.endIndex, offsetBy: -5)
                    if start < end {
                        label = String(t[start..<end])
                        inBody = true
                    }
                }
            } else {
                if t.hasPrefix("-----END ") && t.hasSuffix("-----") {
                    break
                }
                if t.isEmpty { continue }
                if t.contains(":") {
                    if t.uppercased().hasPrefix("DEK-INFO:") {
                        dekInfo = String(t.dropFirst(9)).trimmingCharacters(in: .whitespaces)
                    }
                    continue
                }
                bodyLines.append(t)
            }
        }
        guard let lbl = label, !bodyLines.isEmpty else { return nil }
        let compact = bodyLines.joined().filter { !$0.isWhitespace }
        guard !compact.isEmpty else { return nil }
        return PemBlock(label: lbl, base64: compact, dekInfo: dekInfo)
    }

    private static func decryptLegacyPem(_ ciphertext: Data, dekInfo: String, passphrase: String) throws -> Data {
        let parts = dekInfo.split(separator: ",", maxSplits: 1).map {
            String($0).trimmingCharacters(in: .whitespaces)
        }
        guard parts.count == 2, let iv = hexToData(parts[1]), iv.count >= 8 else {
            throw NSError(domain: "ssh", code: 10, userInfo: [
                NSLocalizedDescriptionKey: "加密私钥头 DEK-Info 格式无效"])
        }
        let algoName = parts[0].uppercased()
        let ccAlg: CCAlgorithm
        let keyLen: Int
        switch algoName {
        case "AES-128-CBC": ccAlg = CCAlgorithm(kCCAlgorithmAES); keyLen = 16
        case "AES-192-CBC": ccAlg = CCAlgorithm(kCCAlgorithmAES); keyLen = 24
        case "AES-256-CBC": ccAlg = CCAlgorithm(kCCAlgorithmAES); keyLen = 32
        case "DES-EDE3-CBC": ccAlg = CCAlgorithm(kCCAlgorithm3DES); keyLen = 24
        default:
            throw NSError(domain: "ssh", code: 11, userInfo: [
                NSLocalizedDescriptionKey: "不支持的传统 PEM 加密算法：\(algoName)"])
        }
        var derived = Data()
        var prev = Data()
        let passData = Data(passphrase.utf8)
        let salt = iv.prefix(8)
        while derived.count < keyLen {
            var input = Data()
            input.append(prev)
            input.append(passData)
            input.append(salt)
            prev = Data(Insecure.MD5.hash(data: input))
            derived.append(prev)
        }
        let key = derived.prefix(keyLen)
        var out = Data(count: ciphertext.count + kCCBlockSizeAES128)
        var outLen = 0
        let status = out.withUnsafeMutableBytes { outPtr in
            ciphertext.withUnsafeBytes { inPtr in
                key.withUnsafeBytes { keyPtr in
                    iv.withUnsafeBytes { ivPtr in
                        CCCrypt(
                            CCOperation(kCCDecrypt),
                            ccAlg,
                            CCOptions(kCCOptionPKCS7Padding),
                            keyPtr.baseAddress, keyLen,
                            ivPtr.baseAddress,
                            inPtr.baseAddress, ciphertext.count,
                            outPtr.baseAddress, outPtr.count,
                            &outLen
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess, outLen > 0 else {
            throw NSError(domain: "ssh", code: 12, userInfo: [
                NSLocalizedDescriptionKey: "私钥解密失败（私钥口令不对）"])
        }
        return out.prefix(outLen)
    }

    private static func hexToData(_ hex: String) -> Data? {
        let chars = Array(hex)
        guard chars.count % 2 == 0 else { return nil }
        var out = Data(capacity: chars.count / 2)
        var i = 0
        while i < chars.count {
            guard let b = UInt8(String(chars[i...(i + 1)]), radix: 16) else { return nil }
            out.append(b)
            i += 2
        }
        return out
    }

    private struct DerReader {
        let bytes: [UInt8]
        var offset: Int = 0

        mutating func readTLV() throws -> (tag: UInt8, value: [UInt8]) {
            guard offset < bytes.count else { throw NSError(domain: "der", code: 1) }
            let tag = bytes[offset]; offset += 1
            guard offset < bytes.count else { throw NSError(domain: "der", code: 2) }
            let first = bytes[offset]; offset += 1
            let length: Int
            if first & 0x80 == 0 {
                length = Int(first)
            } else {
                let count = Int(first & 0x7F)
                guard count > 0, count <= 4, offset + count <= bytes.count else {
                    throw NSError(domain: "der", code: 3)
                }
                var len = 0
                for _ in 0..<count {
                    len = (len << 8) | Int(bytes[offset])
                    offset += 1
                }
                length = len
            }
            guard length >= 0, offset + length <= bytes.count else {
                throw NSError(domain: "der", code: 4)
            }
            let val = Array(bytes[offset..<(offset + length)])
            offset += length
            return (tag, val)
        }

        mutating func readSequence() throws -> DerReader {
            let (tag, val) = try readTLV()
            guard tag == 0x30 else { throw NSError(domain: "der", code: 5) }
            return DerReader(bytes: val)
        }

        mutating func readInteger() throws -> Data {
            let (tag, val) = try readTLV()
            guard tag == 0x02, !val.isEmpty else { throw NSError(domain: "der", code: 6) }
            return Data(val)
        }

        mutating func readOctetString() throws -> Data {
            let (tag, val) = try readTLV()
            guard tag == 0x04 else { throw NSError(domain: "der", code: 7) }
            return Data(val)
        }

        mutating func readOid() throws -> [UInt8] {
            let (tag, val) = try readTLV()
            guard tag == 0x06 else { throw NSError(domain: "der", code: 8) }
            return val
        }
    }

    private static func parsePkcs8Der(_ der: Data, username: String) throws -> [SshAuthAttempt] {
        var top = DerReader(bytes: Array(der))
        var seq = try top.readSequence()
        _ = try seq.readInteger()
        var alg = try seq.readSequence()
        let oid = try alg.readOid()
        let privOctets = try seq.readOctetString()
        if oid == [0x2B, 0x65, 0x70] {
            var inner = DerReader(bytes: Array(privOctets))
            let seed = try inner.readOctetString()
            let key = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
            return [SshAuthAttempt(label: "Ed25519 私钥",
                                   method: .ed25519(username: username, privateKey: key))]
        }
        if oid == [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01] {
            let openssh = try pkcs1RsaDerToOpenSSH(privOctets)
            return try RsaLogin.attempts(username: username, openSshPem: openssh,
                                         passphrase: nil)
        }
        throw NSError(domain: "ssh", code: 13)
    }

    private static func pkcs1RsaDerToOpenSSH(_ der: Data) throws -> String {
        var top = DerReader(bytes: Array(der))
        var seq = try top.readSequence()
        _ = try seq.readInteger() // version
        let n = sshMpint(try seq.readInteger())
        let e = sshMpint(try seq.readInteger())
        let d = sshMpint(try seq.readInteger())
        let p = sshMpint(try seq.readInteger())
        let q = sshMpint(try seq.readInteger())
        _ = try seq.readInteger() // dp
        _ = try seq.readInteger() // dq
        let iqmp = sshMpint(try seq.readInteger())

        var pubBlob = Data()
        appendSshString(&pubBlob, Data("ssh-rsa".utf8))
        appendSshString(&pubBlob, e)
        appendSshString(&pubBlob, n)

        var privBlob = Data()
        let check: UInt32 = 0x13572468
        appendUInt32(&privBlob, check)
        appendUInt32(&privBlob, check)
        appendSshString(&privBlob, Data("ssh-rsa".utf8))
        appendSshString(&privBlob, n)
        appendSshString(&privBlob, e)
        appendSshString(&privBlob, d)
        appendSshString(&privBlob, iqmp)
        appendSshString(&privBlob, p)
        appendSshString(&privBlob, q)
        appendSshString(&privBlob, Data()) // comment
        let rem = privBlob.count % 8
        if rem != 0 {
            for b in 1...(8 - rem) {
                privBlob.append(UInt8(b))
            }
        }

        var outer = Data("openssh-key-v1".utf8)
        outer.append(0x00)
        appendSshString(&outer, Data("none".utf8)) // cipher
        appendSshString(&outer, Data("none".utf8)) // kdf
        appendSshString(&outer, Data())            // kdf options
        appendUInt32(&outer, 1)                    // numberOfKeys
        appendSshString(&outer, pubBlob)
        appendSshString(&outer, privBlob)

        return "-----BEGIN OPENSSH PRIVATE KEY-----\n\(outer.base64EncodedString())\n-----END OPENSSH PRIVATE KEY-----"
    }

    private static func sshMpint(_ raw: Data) -> Data {
        var bytes = Array(raw)
        while bytes.count > 1 && bytes[0] == 0 {
            bytes.removeFirst()
        }
        if bytes.count == 1 && bytes[0] == 0 {
            return Data()
        }
        if let first = bytes.first, (first & 0x80) != 0 {
            bytes.insert(0x00, at: 0)
        }
        return Data(bytes)
    }

    private static func appendUInt32(_ data: inout Data, _ value: UInt32) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private static func appendSshString(_ data: inout Data, _ value: Data) {
        appendUInt32(&data, UInt32(value.count))
        data.append(value)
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

// MARK: - 会话
@MainActor
final class SshSession: ObservableObject {
    @Published var status = "未连接"
    @Published var connected = false
    @Published var pendingFingerprint: String?
    @Published var pendingMismatch = false
    private var fingerprintContinuation: CheckedContinuation<Bool, Never>?
    private var writer: TTYStdinWriter?
    private var client: SSHClient?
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
        guard let address = Keychain.get(host.addrKey), !address.isEmpty else {
            status = "缺少地址或凭据，请编辑服务器补全"
            return
        }
        let attempts: [SshAuthAttempt]
        do {
            attempts = try SshAuth.attempts(host: host)
        } catch {
            let reason = SshErrorText.describe(error, address: address)
            status = "连接失败：\(reason)"
            printNotice(["连接失败：\(reason)"], generation: gen)
            return
        }
        status = "连接中…（先校验指纹，再认证）"
        task = Task { [weak self] in
            var failures: [String] = []
            for attempt in attempts {
                guard let self, self.generation == gen, !Task.isCancelled else { return }
                let validator = FingerprintValidator()
                validator.onFingerprint = { [weak self] fp, blob in
                    guard let self else { return false }
                    return await SshAuth.tofu(host: host, fp: fp, blob: blob) {
                        fp2, mismatch in
                        await self.askFingerprint(fp2, mismatch: mismatch)
                    }
                }
                do {
                    let settings = SSHClientSettings(
                        host: address, port: host.port,
                        authenticationMethod: { attempt.method },
                        hostKeyValidator: .custom(validator))
                    let client = try await SSHClient.connect(to: settings)
                    guard self.generation == gen else {
                        try? await client.close()
                        return
                    }
                    self.client = client
                    self.status = "已连接 \(host.masked)"
                    self.connected = true
                    LinLog.shared.add("SSH", "已连接 \(host.name) \(host.masked)")
                    let cols = self.cols
                    let rows = self.rows
                    try await client.withPTY(
                        SSHChannelRequestEvent.PseudoTerminalRequest(
                            wantReply: true, term: "xterm-256color",
                            terminalCharacterWidth: cols, terminalRowHeight: rows,
                            terminalPixelWidth: 0, terminalPixelHeight: 0,
                            terminalModes: .init([.ECHO: 1]))
                    ) { [weak self] inbound, outbound in
                        await MainActor.run {
                            if self?.generation == gen { self?.writer = outbound }
                        }
                        for try await output in inbound {
                            let buffer: ByteBuffer
                            switch output {
                            case .stdout(let b), .stderr(let b): buffer = b
                            }
                            let bytes = [UInt8](buffer.readableBytesView)
                            await MainActor.run {
                                if self?.generation == gen {
                                    self?.terminalView?.feed(byteArray: bytes[...])
                                }
                            }
                        }
                    }
                    if self.generation == gen {
                        self.status = "已断开"
                        self.connected = false
                        self.writer = nil
                    }
                    return
                } catch {
                    if Task.isCancelled || self.generation != gen { return }
                    // 指纹被拒时底层只报连接错误，这里还原成真正的原因。
                    let reason = SshErrorText.describe(
                        validator.rejected ? SshHostKeyRejected() : error, address: address)
                    if self.connected {
                        // 已经登录成功过，是会话结束或断线，不再换认证方式重连。
                        self.status = "已断开"
                        self.connected = false
                        self.writer = nil
                        self.printNotice(["连接已断开：\(reason)"], generation: gen)
                        LinLog.shared.add("SSH", "连接已断开 \(host.name)：\(reason)")
                        return
                    }
                    failures.append("\(attempt.label)：\(reason)")
                    if validator.rejected || SshErrorText.isFatal(error) { break }
                }
            }
            guard let self, self.generation == gen, let last = failures.last else { return }
            self.status = "连接失败：\(last)"
            self.connected = false
            self.printNotice(["连接失败，共尝试 \(failures.count) 次："]
                + failures.enumerated().map { "\($0.offset + 1). \($0.element)" },
                             generation: gen)
            LinLog.shared.add("SSH", "连接失败 \(host.name)：\(failures.joined(separator: "；"))")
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
        guard let writer else { return }
        var data = bytes
        if ctrlArmed, data.count == 1 {
            let c = data[0]
            if c >= 97 && c <= 122 { data = [c - 96] }
            else if c >= 65 && c <= 90 { data = [c - 64] }
            ctrlArmed = false
        }
        var buffer = ByteBufferAllocator().buffer(capacity: data.count)
        buffer.writeBytes(data)
        Task { try? await writer.write(buffer) }
    }
    func sendText(_ text: String) { send([UInt8](text.utf8)) }
    func resize(cols: Int, rows: Int) {
        self.cols = cols; self.rows = rows
        guard let writer else { return }
        Task { try? await writer.changeSize(cols: cols, rows: rows,
                                             pixelWidth: 0, pixelHeight: 0) }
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
        task?.cancel()
        task = nil
        writer = nil
        connected = false
        if let client {
            Task { try? await client.close() }
            self.client = nil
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

// MARK: - 迁移备份（口令加密）
final class SshImportCancel: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return flag }
    func cancel() { lock.lock(); flag = true; lock.unlock() }
}

enum SshMigration {
    struct ImportedHost: Sendable {
        var host: SshHost
        var address: String
        var secret: String
        var keyPassphrase: String
        var password: String = ""
    }
    struct Payload: Codable {
        var hosts: [SshHost]
        var addresses: [String: String]
        var secrets: [String: String]
        var keyPassphrases: [String: String]?
    }
    private static func key(passphrase: String, salt: Data) -> SymmetricKey {
        var material = Data(passphrase.utf8) + salt
        for _ in 0..<100_000 { material = Data(SHA256.hash(data: material)) }
        return SymmetricKey(data: material)
    }
    /// 导出与梦盒 sshtty v22 完全同格式（SshTermPackEntry.doExportBackup）：
    /// {"magic":"SSHTTY-BACKUP","v":1,"kdf":"PBKDF2WithHmacSHA256","iter":600000,
    ///  "salt":b64(16B),"iv":b64(12B),"ct":b64(AES-256-GCM(store JSON))}
    /// store = {"servers":[{id,name,host,port,user,bw,password,privateKey,
    /// keyPassphrase,authMode}],"hostKeys":{"host:port":"<完整公钥 blob b64>"}}
    /// 导出的包梦盒可直接导入，反之亦然。
    static func exportData(passphrase: String) throws -> Data {
        guard passphrase.count >= 12 else {
            throw NSError(domain: "ssh", code: 30, userInfo: [
                NSLocalizedDescriptionKey: "备份口令至少 12 位"])
        }
        let hosts = SshHostStore.shared.hosts
        guard !hosts.isEmpty else {
            throw NSError(domain: "ssh", code: 31, userInfo: [
                NSLocalizedDescriptionKey: "还没有保存的服务器，先添加再导出"])
        }
        var servers: [[String: Any]] = []
        var hostKeys: [String: String] = [:]
        for h in hosts {
            let address = Keychain.get(h.addrKey) ?? ""
            let secret = Keychain.get(h.secretKey) ?? ""
            let password = Keychain.get(h.passwordKey)
                ?? (h.useKey && secret.contains("PRIVATE KEY") ? "" : secret)
            let privateKey = h.useKey ? secret : ""
            servers.append([
                "id": h.id,
                "name": h.name,
                "host": address,
                "port": h.port,
                "user": h.user,
                "bw": h.bw,
                "password": password,
                "privateKey": privateKey,
                "keyPassphrase": Keychain.get(h.keyPassKey) ?? "",
                "authMode": h.useKey ? "key" : "password",
            ])
            if !address.isEmpty, !h.hostKeyRecord.isEmpty {
                hostKeys["\(address):\(h.port)"] = h.hostKeyRecord
            }
        }
        let store: [String: Any] = ["servers": servers, "hostKeys": hostKeys]
        let plain = try JSONSerialization.data(withJSONObject: store)
        var salt = Data(count: 16)
        var iv = Data(count: 12)
        _ = salt.withUnsafeMutableBytes {
            SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!)
        }
        _ = iv.withUnsafeMutableBytes {
            SecRandomCopyBytes(kSecRandomDefault, 12, $0.baseAddress!)
        }
        let derived = pbkdf2(passData: Data(passphrase.utf8), salt: salt,
                             iterations: 600_000, sha1: false)
        let nonce = try AES.GCM.Nonce(data: iv)
        let sealed = try AES.GCM.seal(plain, using: SymmetricKey(data: derived),
                                      nonce: nonce)
        var ct = sealed.ciphertext
        ct.append(sealed.tag)
        let blob: [String: Any] = [
            "magic": "SSHTTY-BACKUP",
            "v": 1,
            "kdf": "PBKDF2WithHmacSHA256",
            "iter": 600_000,
            "salt": salt.base64EncodedString(),
            "iv": iv.base64EncodedString(),
            "ct": ct.base64EncodedString(),
        ]
        return try JSONSerialization.data(withJSONObject: blob)
    }
    static func importData(_ data: Data, passphrase: String,
                           progress: @escaping @Sendable (Double, String) -> Void = { _, _ in },
                           cancel: SshImportCancel? = nil) throws -> [ImportedHost] {
        guard data.count <= 4_000_000 else {
            throw NSError(domain: "ssh", code: 5, userInfo: [
                NSLocalizedDescriptionKey: "迁移包过大（\(data.count) 字节），已拒绝导入"])
        }
        if data.count > 23 && String(data: data.prefix(7), encoding: .utf8) == "LINSSH1" {
            progress(0.3, "正在解密琳迁移包…")
            let salt = data[7..<23]
            let box = try AES.GCM.SealedBox(combined: data[23...])
            let plain = try AES.GCM.open(box, using: key(passphrase: passphrase, salt: Data(salt)))
            let payload = try JSONDecoder().decode(Payload.self, from: plain)
            progress(1.0, "解密成功，正在导入")
            return payload.hosts.map { h in
                ImportedHost(host: h,
                             address: payload.addresses[h.id] ?? "",
                             secret: payload.secrets[h.id] ?? "",
                             keyPassphrase: payload.keyPassphrases?[h.id] ?? "")
            }
        }
        // 优先精确识别梦盒 SSHTTY-BACKUP v1 迁移包（避免盲试候选导致卡死/闪退）
        if let result = try importSshttyBackupIfMatched(data, passphrase: passphrase,
                                                        progress: progress) {
            return result
        }
        return try importDreambox(data, passphrase: passphrase,
                                  progress: progress, cancel: cancel)
    }
}


extension SshMigration {
    /// 精确解梦盒 VPS 终端 SSHTTY-BACKUP v1 迁移包（对齐 SshTermPackEntry.java）：
    /// {"magic":"SSHTTY-BACKUP","v":1,"kdf":"PBKDF2WithHmacSHA256","iter":600000,
    ///  "salt":"<b64 16B>","iv":"<b64 12B>","ct":"<b64 AES-256-GCM 密文+16B tag>"}
    private static func importSshttyBackupIfMatched(
        _ data: Data,
        passphrase: String,
        progress: @escaping @Sendable (Double, String) -> Void
    ) throws -> [ImportedHost]? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let magic = obj["magic"] as? String,
              magic == "SSHTTY-BACKUP" else {
            return nil
        }
        let version = (obj["v"] as? NSNumber)?.intValue ?? 0
        guard version == 1 else {
            throw NSError(domain: "ssh", code: 10, userInfo: [
                NSLocalizedDescriptionKey: "不支持的梦盒迁移包版本 v=\(version)"])
        }
        let kdfName = (obj["kdf"] as? String) ?? "PBKDF2WithHmacSHA256"
        let useSha1 = kdfName.lowercased().contains("sha1")
        let iter = (obj["iter"] as? NSNumber)?.intValue ?? 600_000
        guard iter >= 100_000 && iter <= 1_000_000 else {
            throw NSError(domain: "ssh", code: 11, userInfo: [
                NSLocalizedDescriptionKey: "梦盒迁移包迭代次数异常（iter=\(iter)）"])
        }
        guard let saltStr = obj["salt"] as? String,
              let ivStr = obj["iv"] as? String,
              let ctStr = obj["ct"] as? String,
              let salt = b64(saltStr),
              let iv = b64(ivStr),
              let ct = b64(ctStr),
              salt.count >= 16 && salt.count <= 64,
              iv.count >= 12 && iv.count <= 32,
              ct.count > 16 else {
            throw NSError(domain: "ssh", code: 12, userInfo: [
                NSLocalizedDescriptionKey: "梦盒迁移包字段不完整或已截断，请确认粘贴了完整 JSON"])
        }
        progress(0.25, "识别到梦盒 SSHTTY-BACKUP（\(kdfName)，\(iter) 次迭代）…")
        let derived = pbkdf2(passData: Data(passphrase.utf8), salt: salt,
                             iterations: iter, sha1: useSha1)
        progress(0.8, "密钥派生完成，正在校验 AES-GCM…")
        let cipher = Data(ct.dropLast(16))
        let tag = Data(ct.suffix(16))
        let plain: Data
        do {
            let nonce = try AES.GCM.Nonce(data: iv)
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: cipher, tag: tag)
            plain = try AES.GCM.open(box, using: SymmetricKey(data: derived))
        } catch {
            throw NSError(domain: "ssh", code: 13, userInfo: [
                NSLocalizedDescriptionKey: "备份口令错误，或梦盒迁移包已损坏"])
        }
        progress(0.95, "解密成功，正在导入服务器与主机指纹…")
        return try ingest(plain)
    }

    /// 兜底导入：处理无 magic 的旧格式或未知 JSON/base64 包装。
    private struct DreamBlob {
        var salt: Data? = nil
        var nonce: Data? = nil
        var cipher: Data
    }
    private static func b64(_ text: String) -> Data? {
        var t = text.replacingOccurrences(of: "\\/", with: "/")
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
            .components(separatedBy: .whitespacesAndNewlines).joined()
        while t.count % 4 != 0 { t += "=" }
        return Data(base64Encoded: t)
    }
    private static func dreamBlobs(_ data: Data) -> [DreamBlob] {
        var blobs: [DreamBlob] = []
        var seen = Set<Data>()
        func add(_ b: DreamBlob) {
            if b.cipher.count > 28, !seen.contains(b.cipher) {
                seen.insert(b.cipher); blobs.append(b)
            }
        }
        guard let text = String(data: data, encoding: .utf8) else {
            add(DreamBlob(cipher: data)); return blobs
        }
        let unescaped = text.replacingOccurrences(of: "\\/", with: "/")
        // JSON 包裹：递归收集字段，salt/nonce/ct/data 分开给的也认
        if let obj = try? JSONSerialization.jsonObject(
            with: Data(unescaped.utf8)) {
            var fields: [String: String] = [:]
            var strings: [String] = []
            func walk(_ o: Any, depth: Int = 0) {
                guard depth < 6 else { return }
                if let d = o as? [String: Any] {
                    for (k, v) in d {
                        if let str = v as? String {
                            fields[k.lowercased()] = str; strings.append(str)
                        } else { walk(v, depth: depth + 1) }
                    }
                } else if let a = o as? [Any] { a.prefix(200).forEach { walk($0, depth: depth + 1) } }
                else if let str = o as? String { strings.append(str) }
            }
            walk(obj)
            let saltStr = ["salt", "s"].compactMap { fields[$0] }.first
            let nonceStr = ["nonce", "iv", "n"].compactMap { fields[$0] }.first
            let dataStr = ["ct", "data", "ciphertext", "cipher", "encrypted",
                           "payload", "content", "blob", "package"]
                .compactMap { fields[$0] }.first
            if let dataStr, let cipher = b64(dataStr) {
                add(DreamBlob(salt: saltStr.flatMap(b64),
                              nonce: nonceStr.flatMap(b64), cipher: cipher))
            }
            // 最长 base64 字段当整包
            for str in strings.sorted(by: { $0.count > $1.count }) {
                if str.count > 100, let raw = b64(str) {
                    add(DreamBlob(cipher: raw)); break
                }
            }
        }
        // 纯 base64 / 混杂文本里最长 base64 串
        if let raw = b64(unescaped) { add(DreamBlob(cipher: raw)) }
        let pattern = "[A-Za-z0-9+/=_-]{100,}"
        if let re = try? NSRegularExpression(pattern: pattern) {
            let ns = unescaped as NSString
            let matches = re.matches(in: unescaped,
                range: NSRange(location: 0, length: ns.length))
                .map { ns.substring(with: $0.range) }
                .sorted { $0.count > $1.count }
            for m in matches.prefix(3) {
                if let raw = b64(m) { add(DreamBlob(cipher: raw)) }
            }
        }
        if blobs.isEmpty { add(DreamBlob(cipher: data)) }
        return blobs
    }

    static func importDreambox(_ data: Data, passphrase: String,
                               progress: @escaping @Sendable (Double, String) -> Void = { _, _ in },
                               cancel: SshImportCancel? = nil) throws -> [ImportedHost] {
        let textProbe = String(data: data, encoding: .utf8) ?? ""
        let structure = textProbe.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{")
            ? "JSON 包裹" : (textProbe.isEmpty ? "原始字节" : "纯文本/base64")
        let b64Len = textProbe.filter {
            $0.isLetter || $0.isNumber || $0 == "+" || $0 == "/" || $0 == "="
        }.count
        var tried = 0
        progress(0.02, "识别结构：\(structure)，base64 约 \(b64Len) 字")
        // 布局候选：(salt, nonce, 密文含tag)
        var layouts: [(Data, Data, Data)] = []
        for blob in dreamBlobs(data) {
            if let salt = blob.salt, let nonce = blob.nonce {
                layouts.append((salt, nonce, blob.cipher))
                if blob.cipher.count > 12 {
                    layouts.append((salt, Data(blob.cipher.prefix(12)),
                                    Data(blob.cipher.dropFirst(12))))
                }
            } else if let salt = blob.salt, blob.cipher.count > 28 {
                layouts.append((salt, Data(blob.cipher.prefix(12)),
                                Data(blob.cipher.dropFirst(12))))
            } else {
                let raw = blob.cipher
                for saltLen in [16, 32, 8, 24] where raw.count > saltLen + 28 {
                    // salt + nonce + cipher
                    layouts.append((Data(raw.prefix(saltLen)),
                        Data(raw[saltLen..<(saltLen + 12)]),
                        Data(raw.dropFirst(saltLen + 12))))
                    // nonce + salt + cipher
                    layouts.append((Data(raw[12..<(12 + saltLen)]),
                        Data(raw.prefix(12)),
                        Data(raw.dropFirst(12 + saltLen))))
                    // salt + cipher，nonce 在尾部 12 字节
                    if raw.count > saltLen + 40 {
                        layouts.append((Data(raw.prefix(saltLen)),
                            Data(raw.suffix(12)),
                            Data(raw.dropFirst(saltLen).dropLast(12))))
                    }
                }
            }
        }
        // KDF 候选，60 万次优先 (插件 v18 说明)
        enum Kdf { case pbkdf2Sha256(Int), pbkdf2Sha1(Int), scrypt(Int), argon2id(Int, Int)
                   case sha256SaltFirst, sha256PassFirst }
        var kdfs: [Kdf] = []
        for iter in [600_000, 120_000, 310_000, 100_000, 60_000, 210_000,
                     50_000, 10_000, 1_000] {
            kdfs.append(.pbkdf2Sha256(iter))
        }
        for iter in [600_000, 310_000, 100_000, 60_000] {
            kdfs.append(.pbkdf2Sha1(iter))
        }
        for n in [16_384, 32_768, 8_192, 1_024] {
            kdfs.append(.scrypt(n))
        }
        kdfs.append(.argon2id(19_456, 2))
        kdfs.append(.argon2id(16_384, 3))
        kdfs.append(.sha256SaltFirst); kdfs.append(.sha256PassFirst)

        func derive(_ kdf: Kdf, salt: Data, passData: Data) -> Data {
            switch kdf {
            case .pbkdf2Sha256(let iter):
                return pbkdf2(passData: passData, salt: salt,
                              iterations: iter, sha1: false)
            case .pbkdf2Sha1(let iter):
                return pbkdf2(passData: passData, salt: salt,
                              iterations: iter, sha1: true)
            case .scrypt(let n):
                return scrypt(passData: passData, salt: salt, n: n, cancel: cancel)
            case .argon2id(let memKiB, let passes):
                return Argon2id120.derive(password: passData, salt: salt,
                                          memoryKiB: memKiB, passes: passes)
                    ?? Data(count: 32)
            case .sha256SaltFirst:
                return Data(SHA256.hash(data: salt + passData))
            case .sha256PassFirst:
                return Data(SHA256.hash(data: passData + salt))
            }
        }
        func tryOpen(key: Data, nonce: Data, cipherAndTag: Data,
                     aad: Data?) -> Data? {
            guard cipherAndTag.count > 16, nonce.count == 12 else { return nil }
            for keyData in [key, Data(key.prefix(16))] {
                let sym = SymmetricKey(data: keyData)
                for tagAtHead in [false, true] {
                    let cipher = tagAtHead ? cipherAndTag.dropFirst(16)
                                           : cipherAndTag.dropLast(16)
                    let tag = tagAtHead ? cipherAndTag.prefix(16)
                                        : cipherAndTag.suffix(16)
                    if let box = try? AES.GCM.SealedBox(
                        nonce: AES.GCM.Nonce(data: nonce),
                        ciphertext: Data(cipher), tag: Data(tag)),
                       let plain = try? (aad.map {
                           try AES.GCM.open(box, using: sym,
                                            authenticating: $0)
                       } ?? AES.GCM.open(box, using: sym)) {
                        return plain
                    }
                    if keyData.count == 32,
                       let box = try? ChaChaPoly.SealedBox(
                        nonce: ChaChaPoly.Nonce(data: nonce),
                        ciphertext: Data(cipher), tag: Data(tag)),
                       let plain = try? (aad.map {
                           try ChaChaPoly.open(box, using: sym,
                                               authenticating: $0)
                       } ?? ChaChaPoly.open(box, using: sym)) {
                        return plain
                    }
                }
            }
            return nil
        }
        let passVariants: [(String, Data, Bool)] = [
            ("UTF-8", Data(passphrase.utf8), false),
            ("UTF-16LE", passphrase.data(using: .utf16LittleEndian) ?? Data(), true),
            ("UTF-16BE", passphrase.data(using: .utf16BigEndian) ?? Data(), true),
        ]
        let totalSteps = max(1, kdfs.count * max(1, layouts.count))
        var step = 0
        for (passName, passData, only600k) in passVariants {
        for aadMode in 0...1 {
            var keyCache: [String: Data] = [:]
            for (kdfIndex, kdf) in kdfs.enumerated() {
                if only600k {
                    guard case .pbkdf2Sha256(600_000) = kdf else { continue }
                }
                for (salt, nonce, cipher) in layouts {
                    if cancel?.cancelled == true {
                        throw NSError(domain: "ssh", code: 6, userInfo: [
                            NSLocalizedDescriptionKey: "已取消导入（已试 \(tried) 个候选）"])
                    }
                    step += 1; tried += 1
                    if tried % 4 == 0 {
                        progress(min(0.98, Double(step) / Double(totalSteps * 2)),
                                 "试解密 \(passName) · 已试 \(tried) 个候选")
                    }
                    let cacheKey = "\(kdfIndex)-\(salt.base64EncodedString())"
                    let key = keyCache[cacheKey] ?? derive(kdf, salt: salt, passData: passData)
                    keyCache[cacheKey] = key
                    if let plain = tryOpen(key: key, nonce: nonce,
                            cipherAndTag: cipher,
                            aad: aadMode == 1 ? salt : nil) {
                        progress(1, "解密成功，正在导入")
                        return try ingest(plain)
                    }
                }
            }
        }
        }
        throw NSError(domain: "ssh", code: 3, userInfo: [
            NSLocalizedDescriptionKey:
                "梦盒迁移包解密失败。诊断：结构=\(structure)，base64 约 \(b64Len) 字，布局 \(layouts.count) 种，已试 \(tried) 个候选。请确认口令正确且粘贴内容完整。"])
    }

    private static func pbkdf2(passData: Data, salt: Data,
                               iterations: Int, sha1: Bool) -> Data {
        var out = Data(count: 32)
        let pass = passData.map { Int8(bitPattern: $0) }
        let status = out.withUnsafeMutableBytes { outBuf in
            salt.withUnsafeBytes { saltBuf in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    pass, pass.count,
                    saltBuf.bindMemory(to: UInt8.self).baseAddress,
                    salt.count,
                    CCPseudoRandomAlgorithm(sha1 ? kCCPRFHmacAlgSHA1
                                                  : kCCPRFHmacAlgSHA256),
                    UInt32(iterations),
                    outBuf.bindMemory(to: UInt8.self).baseAddress, 32)
            }
        }
        return status == kCCSuccess ? out : Data(count: 32)
    }

    /// scrypt (r=8,p=1,dkLen=32)，128 * r = 1024 字节块（256 个 UInt32）。
    private static func scrypt(passData: Data, salt: Data,
                               n: Int, cancel: SshImportCancel? = nil) -> Data {
        guard n >= 2, (n & (n - 1)) == 0 else { return Data(count: 32) }
        func pbkdf2Raw(_ pass: Data, _ salt: Data, _ len: Int) -> Data {
            var out = Data(count: len)
            _ = out.withUnsafeMutableBytes { outBuf in
                salt.withUnsafeBytes { saltBuf in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        [UInt8](pass).map { Int8(bitPattern: $0) }, pass.count,
                        saltBuf.bindMemory(to: UInt8.self).baseAddress,
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        1, outBuf.bindMemory(to: UInt8.self).baseAddress,
                        len)
                }
            }
            return out
        }
        func salsa208(_ b: inout [UInt32]) {
            var x = b
            func qr(_ a: Int, _ c: Int, _ d: Int, _ e: Int) {
                x[c] ^= (x[a] &+ x[e]) << 7 | (x[a] &+ x[e]) >> 25
                x[d] ^= (x[c] &+ x[a]) << 9 | (x[c] &+ x[a]) >> 23
                x[e] ^= (x[d] &+ x[c]) << 13 | (x[d] &+ x[c]) >> 19
                x[a] ^= (x[e] &+ x[d]) << 18 | (x[e] &+ x[d]) >> 14
            }
            for _ in 0..<4 {
                qr(0, 4, 8, 12); qr(5, 9, 13, 1)
                qr(10, 14, 2, 6); qr(15, 3, 7, 11)
                qr(0, 1, 2, 3); qr(5, 6, 7, 4)
                qr(10, 11, 8, 9); qr(15, 12, 13, 14)
            }
            for i in 0..<16 { b[i] = b[i] &+ x[i] }
        }
        func blockMix(_ input: [UInt32]) -> [UInt32] {
            guard input.count >= 256 else { return input }
            var x = Array(input[240..<256])
            var y = [UInt32](repeating: 0, count: 256)
            for i in 0..<16 {
                for j in 0..<16 { x[j] ^= input[i * 16 + j] }
                salsa208(&x)
                y.replaceSubrange((i * 16)..<(i * 16 + 16), with: x)
            }
            var out = [UInt32](repeating: 0, count: 256)
            for i in 0..<8 {
                out.replaceSubrange((i * 16)..<(i * 16 + 16),
                                    with: y[(i * 32)..<(i * 32 + 16)])
                out.replaceSubrange(((i + 8) * 16)..<((i + 8) * 16 + 16),
                    with: y[(i * 32 + 16)..<(i * 32 + 32)])
            }
            return out
        }
        func words(_ d: Data) -> [UInt32] {
            (0..<(d.count / 4)).map {
                UInt32(d[$0 * 4]) | UInt32(d[$0 * 4 + 1]) << 8
                    | UInt32(d[$0 * 4 + 2]) << 16
                    | UInt32(d[$0 * 4 + 3]) << 24
            }
        }
        // r=8 -> block size = 128 * r = 1024 bytes = 256 UInt32 words
        var block = words(pbkdf2Raw(passData, salt, 1024))
        guard block.count == 256 else { return Data(count: 32) }
        var v: [[UInt32]] = []
        v.reserveCapacity(n)
        for idx in 0..<n {
            if idx % 256 == 0, cancel?.cancelled == true { return Data(count: 32) }
            v.append(block)
            block = blockMix(block)
        }
        for idx in 0..<n {
            if idx % 256 == 0, cancel?.cancelled == true { return Data(count: 32) }
            let j = Int(block[240] & UInt32(n - 1))
            for i in 0..<256 { block[i] ^= v[j][i] }
            block = blockMix(block)
        }
        var blockData = Data()
        blockData.reserveCapacity(1024)
        for w in block {
            blockData.append(contentsOf: [UInt8(w & 0xff),
                UInt8((w >> 8) & 0xff), UInt8((w >> 16) & 0xff),
                UInt8((w >> 24) & 0xff)])
        }
        return pbkdf2Raw(passData, blockData, 32)
    }

    /// 将梦盒 hostKeys 值（OpenSSH wire 公钥 base64）转为 SHA256:... 指纹；
    /// 已是 SHA256: 前缀的原样保留，旧版 MD5 (aa:bb:...) 忽略等首次连接重新 TOFU。
    private static func fingerprintFromHostKeyRecord(_ record: String) -> String {
        let trimmed = record.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.hasPrefix("SHA256:") { return trimmed }
        if trimmed.range(of: #"^([0-9a-fA-F]{2}:){15}[0-9a-fA-F]{2}$"#,
                         options: .regularExpression) != nil {
            return ""
        }
        guard let blob = b64(trimmed), !blob.isEmpty else { return "" }
        let digest = SHA256.hash(data: blob)
        return "SHA256:" + Data(digest).base64EncodedString()
            .trimmingCharacters(in: CharacterSet(charactersIn: "="))
    }

    /// 解析梦盒 SSHTTY 明文（{"servers":[...], "hostKeys":{"host:port":"<b64>"}}）
    /// 及通用别名，返回纯值类型供主线程合并入库。
    private static func ingest(_ plain: Data) throws -> [ImportedHost] {
        guard let obj = try? JSONSerialization.jsonObject(with: plain) else {
            throw NSError(domain: "ssh", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "解密成功但内容不是 JSON，格式待对齐"])
        }
        var rows: [[String: Any]] = []
        var hostKeys: [String: String] = [:]
        if let arr = obj as? [[String: Any]] {
            rows = arr
        } else if let dict = obj as? [String: Any] {
            for key in ["servers", "hosts", "nodes", "list", "items", "data"] {
                if let arr = dict[key] as? [[String: Any]] { rows = arr; break }
            }
            if let hk = dict["hostKeys"] as? [String: Any] {
                for (k, v) in hk {
                    if let s = v as? String { hostKeys[k] = s }
                }
            }
        }
        guard !rows.isEmpty else {
            throw NSError(domain: "ssh", code: 5, userInfo: [
                NSLocalizedDescriptionKey: "解密成功但没找到服务器列表，字段待对齐"])
        }
        func str(_ r: [String: Any], _ keys: [String]) -> String {
            for k in keys {
                if let v = r[k] as? String, !v.isEmpty { return v }
                if let v = r[k] as? NSNumber { return v.stringValue }
            }
            return ""
        }
        var out: [ImportedHost] = []
        for r in rows {
            let address = str(r, ["host", "ip", "address", "hostname", "server"])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let user = str(r, ["user", "username", "login", "account"])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !address.isEmpty, !user.isEmpty else { continue }
            let port = Int(str(r, ["port"])) ?? 22
            let keyText = str(r, ["privateKey", "private_key", "key", "identity"])
            let keyPass = str(r, ["keyPassphrase", "key_passphrase", "passphrase"])
            let password = str(r, ["password", "pass", "pwd"])
            let authMode = str(r, ["authMode", "auth_mode", "auth"]).lowercased()
            let useKey: Bool
            if authMode == "key" || authMode == "privatekey" {
                useKey = !keyText.isEmpty || password.isEmpty
            } else if authMode == "password" {
                useKey = false
            } else {
                useKey = !keyText.isEmpty
            }
            let rawName = str(r, ["name", "title", "remark", "label"])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let rawId = str(r, ["id"])
            var host = SshHost(
                id: rawId.isEmpty ? UUID().uuidString : rawId,
                name: rawName.isEmpty ? address : rawName,
                user: user,
                port: port > 0 && port <= 65535 ? port : 22,
                useKey: useKey)
            host.bw = max(10, Int(str(r, ["bw"])) ?? 1000)
            let inlineFp = str(r, ["fingerprint", "hostKeyFingerprint"])
            if !inlineFp.isEmpty {
                host.fingerprint = fingerprintFromHostKeyRecord(inlineFp)
                if !inlineFp.hasPrefix("SHA256:") { host.hostKeyRecord = inlineFp }
            } else if let hkRec = hostKeys["\(address):\(host.port)"] {
                host.fingerprint = fingerprintFromHostKeyRecord(hkRec)
                host.hostKeyRecord = hkRec
            }
            let chosenSecret = useKey ? keyText : password
            out.append(ImportedHost(host: host, address: address,
                                    secret: chosenSecret, keyPassphrase: keyPass,
                                    password: password))
        }
        guard !out.isEmpty else {
            throw NSError(domain: "ssh", code: 5, userInfo: [
                NSLocalizedDescriptionKey: "解密成功但没有有效的服务器条目"])
        }
        return out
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
        let key = Curve25519.Signing.PrivateKey()
        secret = key.makeSSHRepresentation(comment: "lin-ios")
        generatedPublic = Self.publicLine(key.publicKey.rawRepresentation)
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
    private static func publicLine(_ raw: Data) -> String {
        var wire = Data()
        func put(_ d: Data) {
            var len = UInt32(d.count).bigEndian
            wire.append(Data(bytes: &len, count: 4)); wire.append(d)
        }
        put(Data("ssh-ed25519".utf8))
        put(raw)
        return "ssh-ed25519 \(wire.base64EncodedString()) lin-ios"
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
