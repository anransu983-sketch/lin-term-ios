import Citadel
import Foundation
import NIOCore
import NIOPosix
import NIOSSH

/// 把 SSH 错误写成能直接看懂、能拿来排障的中文。
/// Citadel / NIOSSH 的错误没有本地化文案，localizedDescription 只会给出
/// “The operation couldn’t be completed…”，所以这里按类型说明，并附上原始错误。
enum SshErrorText {
    /// 换一种认证方式也不会好转的错误：连不上、超时、指纹没通过、协商不成。
    static func isFatal(_ error: Error) -> Bool {
        if error is SshHostKeyRejected || error is NIOConnectionError
            || error is ChannelError || error is IOError {
            return true
        }
        return (error as? NIOSSHError)?.type == .keyExchangeNegotiationFailure
    }

    /// 一行说明。地址和端口会被隐去，界面和日志里都不露。
    static func describe(_ error: Error, address: String) -> String {
        let explanation: String
        switch error {
        case is SshHostKeyRejected:
            return "主机指纹未被信任，已在认证前断开"
        case let error as SSHClientError:
            switch error {
            case .allAuthenticationOptionsFailed:
                explanation = "服务器拒绝了这种登录方式（用户名、密码或密钥不对，公钥没加到服务器，或服务器没开放这种方式）"
            case .unsupportedPasswordAuthentication:
                explanation = "服务器不允许密码登录"
            case .unsupportedPrivateKeyAuthentication:
                explanation = "服务器不允许私钥登录"
            case .unsupportedHostBasedAuthentication:
                explanation = "服务器不允许基于主机的认证"
            case .channelCreationFailed:
                explanation = "登录后无法打开会话通道"
            }
        case let error as ChannelError:
            switch error {
            case .connectTimeout:
                explanation = "超时：服务器没有及时响应，或确认指纹用了超过 10 秒（再点一次“连接”即可）"
            case .alreadyClosed:
                return "会话已结束"
            default:
                explanation = "连接已中断"
            }
        case is NIOConnectionError:
            explanation = "连不上服务器，请检查地址、端口、防火墙和网络"
        case is IOError:
            explanation = "网络中断"
        case let error as NIOSSHError:
            explanation = error.type == .keyExchangeNegotiationFailure
                ? "加密算法协商失败，服务器和琳终端没有共同支持的算法" : "SSH 协议错误"
        case let error as SSHClient.CommandFailed:
            return "远端 shell 已退出（退出码 \(error.exitCode)）"
        default:
            let ns = error as NSError
            // 本 App 自己抛的错误已经是中文说明。
            if let text = ns.userInfo[NSLocalizedDescriptionKey] as? String {
                return redact(text, address: address)
            }
            explanation = "连接出错"
        }
        return "\(explanation)［\(redact(raw(error), address: address))］"
    }

    private static func raw(_ error: Error) -> String {
        // NIOSSHError 等自带 description；普通枚举补上类型名。
        let text = String(describing: error)
        let type = String(describing: Swift.type(of: error))
        return text.contains(type) ? text : "\(type).\(text)"
    }

    /// 隐去地址和端口，并去掉控制字符（原文可能含服务器发来的内容，会写进终端）。
    private static func redact(_ text: String, address: String) -> String {
        var out = text
        if !address.isEmpty {
            out = out.replacingOccurrences(of: address, with: "***", options: .caseInsensitive)
        }
        for pattern in [#"\b\d{1,3}(\.\d{1,3}){3}\b"#,
                        #"(?<![0-9A-Za-z:])[0-9A-Fa-f]{0,4}(:[0-9A-Fa-f]{0,4}){2,7}(?![0-9A-Za-z:])"#,
                        #"(?<=\*\*\*:|\bport )\d{1,5}\b"#] {
            out = out.replacingOccurrences(of: pattern, with: "***", options: .regularExpression)
        }
        let cleaned = out.unicodeScalars.map {
            CharacterSet.controlCharacters.contains($0) ? " " : Character($0)
        }
        return String(cleaned.prefix(600))
    }
}
