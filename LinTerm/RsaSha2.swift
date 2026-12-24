import Citadel
import Crypto
import _CryptoExtras
import Foundation
import NIOCore
import NIOSSH

// RSA 私钥登录（RFC 8332 rsa-sha2-256 / rsa-sha2-512）。
// Citadel 自带的 RSA 只会 ssh-rsa（SHA-1），OpenSSH 8.8 起默认拒收。

/// 一次认证尝试：label 用于失败时告诉用户试过什么。
struct SshAuthAttempt {
    let label: String
    let method: SSHAuthenticationMethod
}

protocol RsaSha2Variant {
    static var algorithm: String { get }
    static func sign(_ data: some DataProtocol, with key: _RSA.Signing.PrivateKey) throws -> Data
    static func verify(_ signature: Data, for data: some DataProtocol,
                       with key: _RSA.Signing.PublicKey) -> Bool
}

enum RsaSha256: RsaSha2Variant {
    static let algorithm = "rsa-sha2-256"
    static func sign(_ data: some DataProtocol, with key: _RSA.Signing.PrivateKey) throws -> Data {
        try key.signature(for: SHA256.hash(data: data), padding: .insecurePKCS1v1_5).rawRepresentation
    }
    static func verify(_ signature: Data, for data: some DataProtocol,
                       with key: _RSA.Signing.PublicKey) -> Bool {
        key.isValidSignature(.init(rawRepresentation: signature),
                             for: SHA256.hash(data: data), padding: .insecurePKCS1v1_5)
    }
}

enum RsaSha512: RsaSha2Variant {
    static let algorithm = "rsa-sha2-512"
    static func sign(_ data: some DataProtocol, with key: _RSA.Signing.PrivateKey) throws -> Data {
        try key.signature(for: SHA512.hash(data: data), padding: .insecurePKCS1v1_5).rawRepresentation
    }
    static func verify(_ signature: Data, for data: some DataProtocol,
                       with key: _RSA.Signing.PublicKey) -> Bool {
        key.isValidSignature(.init(rawRepresentation: signature),
                             for: SHA512.hash(data: data), padding: .insecurePKCS1v1_5)
    }
}

struct RsaSha2Signature<Variant: RsaSha2Variant>: NIOSSHSignatureProtocol {
    static var signaturePrefix: String { Variant.algorithm }
    let rawRepresentation: Data

    func write(to buffer: inout ByteBuffer) -> Int {
        buffer.writeSshString(rawRepresentation)
    }
    static func read(from buffer: inout ByteBuffer) throws -> Self {
        guard let length = buffer.readInteger(as: UInt32.self),
              let bytes = buffer.readBytes(length: Int(length)) else {
            throw CitadelError.invalidSignature
        }
        return Self(rawRepresentation: Data(bytes))
    }
}

struct RsaSha2PublicKey<Variant: RsaSha2Variant>: NIOSSHPublicKeyProtocol {
    static var publicKeyPrefix: String { Variant.algorithm }
    /// 无多余前导零的大端整数。
    let exponent: Data
    let modulus: Data
    let key: _RSA.Signing.PublicKey

    var rawRepresentation: Data {
        var buffer = ByteBuffer()
        buffer.writeSshMpint(exponent)
        buffer.writeSshMpint(modulus)
        return Data(buffer.readableBytesView)
    }

    func isValidSignature<D: DataProtocol>(_ signature: NIOSSHSignatureProtocol, for data: D) -> Bool {
        guard let signature = signature as? RsaSha2Signature<Variant> else { return false }
        return Variant.verify(signature.rawRepresentation, for: data, with: key)
    }

    /// RFC 8332 §3：签名算法名是 rsa-sha2-*，但公钥 blob 里的类型仍须是 ssh-rsa。
    /// NIOSSH 两处都写 publicKeyPrefix，且总是先写完类型名再调用本方法，
    /// 所以这里退回去把刚写下的类型名换成 ssh-rsa。返回值是净增字节数，
    /// NIOSSH 拿它加上类型名的长度当 blob 长度，因此要扣掉退回的部分。
    func write(to buffer: inout ByteBuffer) -> Int {
        var typeName = ByteBuffer()
        typeName.writeSshString(Data(Variant.algorithm.utf8))
        let start = buffer.writerIndex
        let typeStart = start - typeName.readableBytes
        if typeStart >= buffer.readerIndex,
           buffer.getSlice(at: typeStart, length: typeName.readableBytes) == typeName {
            buffer.moveWriterIndex(to: typeStart)
            buffer.writeSshString(Data("ssh-rsa".utf8))
        }
        buffer.writeSshMpint(exponent)
        buffer.writeSshMpint(modulus)
        return buffer.writerIndex - start
    }

    /// 只用于客户端登录，不注册为主机公钥算法，NIOSSH 不会走到这里。
    static func read(from buffer: inout ByteBuffer) throws -> Self {
        throw CitadelError.unsupported
    }
}

struct RsaSha2PrivateKey<Variant: RsaSha2Variant>: NIOSSHPrivateKeyProtocol {
    static var keyPrefix: String { Variant.algorithm }
    private let key: _RSA.Signing.PrivateKey
    private let sshPublicKey: RsaSha2PublicKey<Variant>
    var publicKey: NIOSSHPublicKeyProtocol { sshPublicKey }

    init(_ rsa: OpenSshPrivateKey.Rsa) throws {
        key = try _RSA.Signing.PrivateKey(n: rsa.n, e: rsa.e, d: rsa.d, p: rsa.p, q: rsa.q)
        sshPublicKey = RsaSha2PublicKey(exponent: rsa.e, modulus: rsa.n, key: key.publicKey)
    }

    func signature<D: DataProtocol>(for data: D) throws -> NIOSSHSignatureProtocol {
        RsaSha2Signature<Variant>(rawRepresentation: try Variant.sign(data, with: key))
    }
}

/// 只递出一把私钥的认证委托（Citadel 的内置构造器只收它自己的 RSA 类型）。
final class SingleKeyAuth: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {
    private let username: String
    private let key: NIOSSHPrivateKey
    init(username: String, key: NIOSSHPrivateKey) {
        self.username = username
        self.key = key
    }
    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        guard availableMethods.contains(.publicKey) else {
            nextChallengePromise.fail(SSHClientError.unsupportedPrivateKeyAuthentication)
            return
        }
        nextChallengePromise.succeed(NIOSSHUserAuthenticationOffer(
            username: username, serviceName: "", offer: .privateKey(.init(privateKey: key))))
    }
}

enum RsaLogin {
    /// Citadel 每条连接只问一次自定义委托，所以每种签名算法各用一次连接。
    /// 256 排第一：OpenSSH 和 Dropbear 都收；ssh-rsa 垫底，留给 2016 年以前的老服务器。
    static func attempts(username: String, openSshPem: String,
                         passphrase: Data?) throws -> [SshAuthAttempt] {
        guard case .rsa(let rsa) = try OpenSshPrivateKey.parse(
            pem: openSshPem, passphrase: passphrase) else {
            throw OpenSshPrivateKey.ParseError.unsupportedKeyType
        }
        let sha256 = try RsaSha2PrivateKey<RsaSha256>(rsa)
        let sha512 = try RsaSha2PrivateKey<RsaSha512>(rsa)
        let legacy = try Insecure.RSA.PrivateKey(sshRsa: openSshPem, decryptionKey: passphrase)
        return [
            SshAuthAttempt(label: "RSA 私钥（rsa-sha2-256）", method: .custom(
                SingleKeyAuth(username: username, key: NIOSSHPrivateKey(custom: sha256)))),
            SshAuthAttempt(label: "RSA 私钥（rsa-sha2-512）", method: .custom(
                SingleKeyAuth(username: username, key: NIOSSHPrivateKey(custom: sha512)))),
            SshAuthAttempt(label: "RSA 私钥（ssh-rsa，老服务器）",
                           method: .rsa(username: username, privateKey: legacy)),
        ]
    }
}

/// OpenSSH 新格式私钥解析。Citadel 的解析器不公开 RSA 的 n/e/d/p/q，也不认 ECDSA。
enum OpenSshPrivateKey {
    struct Rsa {
        /// 均为无多余前导零的大端整数。
        let n, e, d, p, q: Data
    }
    case rsa(Rsa)
    case p256(P256.Signing.PrivateKey)
    case p384(P384.Signing.PrivateKey)
    case p521(P521.Signing.PrivateKey)

    enum ParseError: Error {
        case malformed, unsupportedCipher, unsupportedKeyType, wrongPassphrase
    }

    static func parse(pem: String, passphrase: Data?) throws -> OpenSshPrivateKey {
        let body = pem.components(separatedBy: .newlines)
            .filter { !$0.hasPrefix("-----") }.joined()
        guard let data = Data(base64Encoded: body) else { throw ParseError.malformed }
        var buffer = ByteBuffer(bytes: data)
        guard buffer.readString(length: 15) == "openssh-key-v1\0",
              let cipher = buffer.readSshText(),
              let kdf = buffer.readSshText(),
              var kdfOptions = buffer.readSshSlice(),
              buffer.readInteger(as: UInt32.self) == 1,
              buffer.readSshSlice() != nil,
              let sealed = buffer.readSshSlice() else { throw ParseError.malformed }

        var secret = sealed
        if cipher != "none" {
            let keyLength: Int
            switch cipher {
            case "aes128-ctr": keyLength = 16
            case "aes192-ctr": keyLength = 24
            case "aes256-ctr": keyLength = 32
            default: throw ParseError.unsupportedCipher
            }
            guard kdf == "bcrypt" else { throw ParseError.unsupportedCipher }
            guard let passphrase, !passphrase.isEmpty else { throw ParseError.wrongPassphrase }
            guard let salt = kdfOptions.readSshSlice(),
                  let rounds = kdfOptions.readInteger(as: UInt32.self), rounds <= 1024,
                  let derived = BcryptPbkdf.derive(
                    password: passphrase, salt: Data(salt.readableBytesView),
                    rounds: Int(rounds), count: keyLength + 16) else { throw ParseError.malformed }
            let plain = try AES._CTR.decrypt(
                Data(sealed.readableBytesView),
                using: SymmetricKey(data: derived[..<keyLength]),
                nonce: AES._CTR.Nonce(nonceBytes: derived[keyLength...]))
            secret = ByteBuffer(bytes: plain)
        }
        guard let check = secret.readInteger(as: UInt32.self),
              check == secret.readInteger(as: UInt32.self) else {
            throw cipher == "none" ? ParseError.malformed : ParseError.wrongPassphrase
        }
        guard let type = secret.readSshText() else { throw ParseError.malformed }
        switch type {
        case "ssh-rsa":
            guard let n = secret.readSshMpint(), let e = secret.readSshMpint(),
                  let d = secret.readSshMpint(), secret.readSshMpint() != nil,
                  let p = secret.readSshMpint(), let q = secret.readSshMpint() else {
                throw ParseError.malformed
            }
            return .rsa(Rsa(n: n, e: e, d: d, p: p, q: q))
        case "ecdsa-sha2-nistp256":
            return .p256(try .init(rawRepresentation: ecdsaScalar(&secret, size: 32)))
        case "ecdsa-sha2-nistp384":
            return .p384(try .init(rawRepresentation: ecdsaScalar(&secret, size: 48)))
        case "ecdsa-sha2-nistp521":
            return .p521(try .init(rawRepresentation: ecdsaScalar(&secret, size: 66)))
        default:
            throw ParseError.unsupportedKeyType
        }
    }

    private static func ecdsaScalar(_ buffer: inout ByteBuffer, size: Int) throws -> Data {
        guard buffer.readSshSlice() != nil, buffer.readSshSlice() != nil, // 曲线名、公钥点
              let scalar = buffer.readSshMpint(), scalar.count <= size else {
            throw ParseError.malformed
        }
        return Data(count: size - scalar.count) + scalar
    }
}

private extension ByteBuffer {
    @discardableResult
    mutating func writeSshString(_ data: Data) -> Int {
        writeInteger(UInt32(data.count)) + writeBytes(data)
    }
    /// 正整数：最高位为 1 时补一个零字节。
    mutating func writeSshMpint(_ magnitude: Data) {
        let needsZero = (magnitude.first ?? 0) & 0x80 != 0
        writeSshString(needsZero ? Data([0]) + magnitude : magnitude)
    }
    mutating func readSshSlice() -> ByteBuffer? {
        guard let length = readInteger(as: UInt32.self) else { return nil }
        return readSlice(length: Int(length))
    }
    mutating func readSshText() -> String? {
        readSshSlice().map { String(buffer: $0) }
    }
    mutating func readSshMpint() -> Data? {
        readSshSlice().map { Data($0.readableBytesView.drop(while: { $0 == 0 })) }
    }
}
