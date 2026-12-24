import Foundation
import SwiftUI
import UIKit
import Citadel
import NIOCore
import NIOSSH

// MARK: - 一键测试/管理（移植梦盒 sshtty v22 SshTermPackEntry 的 exec 通道）
// 远端命令与解析逻辑照源码原文：脱离会话 nohup 跑、pidfile 判存活、
// 状态轮询读日志尾、报告链接机器原文提取、日志洗 ANSI 颜色码。
// 指纹 TOFU 与终端同一套：validateHostKey 在认证前，变化拒绝（可确认信任新指纹）。

enum OneClickTool: String, Identifiable, CaseIterable {
    case tq, ecs, ipq, nq, cf, tune
    var id: String { rawValue }
    var title: String {
        switch self {
        case .tq: return "📶 一键 TQ"
        case .ecs: return "👹 一键融合怪"
        case .ipq: return "🩺 一键 IP 体检"
        case .nq: return "📊 一键 NodeQuality"
        case .cf: return "☁️ 一键 CF"
        case .tune: return "🚀 一键调优"
        }
    }
    var sub: String {
        switch self {
        case .tq: return "TcpQuality 完整脚本（--all）：三网回程＋教育网＋国际互联＋单线程测速，全套跑完通常十几分钟。在服务器上脱离会话运行，关掉本页也不中断，回来点服务器的「TQ 结果」继续看。"
        case .ecs: return "融合怪完全体（顺序测试）：系统信息＋CPU/硬盘＋流媒体解锁＋三网回程，全套平均约 7 分钟。在服务器上脱离会话运行，关掉本页也不中断，回来点结果继续看。"
        case .ipq: return "IP 质量体检（完整版）：IP 归属/风险评分/流媒体解锁/黑名单全测，约 2–3 分钟。报告默认给 IP 打码。在服务器上脱离会话运行，关掉本页也不中断。"
        case .nq: return "NodeQuality 全家桶：硬件检测＋IP 质量＋网络质量＋回程路由四合一，在沙箱里跑、测完自动清理不留痕，全套约 5–15 分钟。注意：它内部跑的 IP 质量结果只进 NQ 报告页，IP 本身在报告里是完整展示的，公开发帖前留意。"
        case .cf: return "一键给这台机套 Cloudflare 自动出节点，不做反代：CF 橙云 DNS（只 node-hk）+ SSL 严格 + 证书，再装 Xray 出 VLESS+WS 节点（走 CF、443），全自动约 2–3 分钟。机上要先有 /root/.cf.ini（Cloudflare API token），没有会直接停手提示。跑完给出节点订阅与节点链接，可复制后粘贴到梦盒或代理 App 导入。"
        case .tune: return "Tcpfit 调优（已审计版 v0.5.9，下载先验哈希、关遥测）。基础：只写 sysctl＋initcwnd 按套餐带宽算缓冲，约 1 分钟。完整版：基础＋sweep 实测限速器拐点＋按拐点给整张网卡整形，约十几分钟，1000M 档约烧 16GB 流量；对端自动挑美西公共节点。调前留底在日志开头；效果不好可一键回滚到调优前。"
        }
    }
    var startLabel: String {
        switch self {
        case .tq: return "开始跑 TQ"
        case .ecs: return "开始跑融合怪"
        case .ipq: return "开始跑 IP 体检"
        case .nq: return "开始跑 NodeQuality"
        case .cf: return "开始跑一键 CF"
        case .tune: return "基础调优"
        }
    }
    var runningText: String {
        switch self {
        case .tq: return "⏳ TQ 运行中…（完整全套，通常十几分钟）"
        case .ecs: return "⏳ 融合怪运行中…（完全体全套，约 7 分钟）"
        case .ipq: return "⏳ IP 体检运行中…（约 2–3 分钟）"
        case .nq: return "⏳ NodeQuality 运行中…（四合一全套，约 5–15 分钟）"
        case .cf: return "⏳ 一键 CF 运行中…（CF 配置 + nginx + 证书 + Xray 节点，约 2–3 分钟）"
        case .tune: return "⏳ 调优/回滚执行中…"
        }
    }
    var doneText: String {
        switch self {
        case .tq: return "✅ TQ 已完成，报告链接："
        case .ecs: return "✅ 融合怪已跑完，结果在下面日志尾部。"
        case .ipq: return "✅ IP 体检已完成，结果在下面日志里。"
        case .nq: return "✅ NodeQuality 已跑完，结果在下面日志尾部。"
        case .cf: return "✅ 一键 CF 已跑完，节点订阅见下面。"
        case .tune: return "已结束（下面是日志；当前关键参数见绿字）"
        }
    }
    var doneUrlText: String {
        switch self {
        case .ecs: return "✅ 融合怪已跑完，分享链接："
        case .ipq: return "✅ IP 体检已完成，报告链接："
        case .nq: return "✅ NodeQuality 已跑完，报告链接："
        default: return doneText
        }
    }
    var idleText: String {
        switch self {
        case .tq: return "还没有跑过 TQ，或上次的日志已被清理。点下面开始。"
        case .ecs: return "还没有跑过融合怪，或上次的日志已被清理。点下面开始。"
        case .ipq: return "还没有跑过 IP 体检，或上次的日志已被清理。点下面开始。"
        case .nq: return "还没有跑过 NodeQuality，或上次的日志已被清理。点下面开始。"
        case .cf: return "还没有跑过一键 CF，或上次的日志已被清理。点下面开始。"
        case .tune: return "这台还没调优过，点「基础调优」。"
        }
    }
    /// 远端目录工具名 / pidfile / logfile（照源码）
    var dirName: String { self == .tune ? "tcpfit" : rawValue }
    var pidName: String { self == .tune ? "tune.pid" : "\(rawValue).pid" }
    var logName: String { self == .tune ? "tune.log" : "\(rawValue).log" }
}

struct OneClickState {
    var running = false
    var url = ""
    var subUrl = ""
    var vless = ""
    var needsToken = false
    var sysctl = ""
    var tail = ""
}

enum OneClickEngine {
    // 远端脚本下载（照源码 C-12）：只走 HTTPS、限时限大小、验 shebang。
    static func downloadScript(_ file: String, _ url: String) -> String {
        "curl --proto '=https' --tlsv1.2 -fsSL --max-time 120 "
            + "--max-filesize 10485760 -o \(file) \(url)"
            + " && [ -s \(file) ] && [ \"$(head -c 2 \(file))\" = '#!' ]"
    }

    static func startCmd(_ tool: OneClickTool, bw: Int, mode: String = "") -> String {
        let launch: String
        switch tool {
        case .tq:
            launch = "if \(downloadScript("runTcpQuality.sh", "https://raw.githubusercontent.com/ibsgss/TcpQuality/main/runTcpQuality.sh")); then nohup env TERM=xterm-256color bash runTcpQuality.sh --all > tq.log 2>&1 < /dev/null & echo $! > tq.pid; echo STARTED; else echo DOWNLOADFAIL; fi"
        case .ecs:
            launch = "if \(downloadScript("ecs.sh", "https://gitlab.com/spiritysdx/za/-/raw/main/ecs.sh")); then nohup env TERM=xterm-256color bash ecs.sh -m 1 > ecs.log 2>&1 < /dev/null & echo $! > ecs.pid; echo STARTED; else echo DOWNLOADFAIL; fi"
        case .ipq:
            // 不带 -f：报告默认 IP 打码；-y 自动同意安装缺失依赖。
            launch = "if \(downloadScript("ipq.sh", "https://raw.githubusercontent.com/xykt/IPQuality/main/ip.sh")); then nohup env TERM=xterm-256color bash ipq.sh -y > ipq.log 2>&1 < /dev/null & echo $! > ipq.pid; echo STARTED; else echo DOWNLOADFAIL; fi"
        case .nq:
            launch = "if \(downloadScript("nq.sh", "https://run.nodequality.com")); then nohup env TERM=xterm-256color bash nq.sh > nq.log 2>&1 < /dev/null & echo $! > nq.pid; echo STARTED; else echo DOWNLOADFAIL; fi"
        case .cf:
            launch = "if [ ! -f /root/.cf.ini ]; then echo NEEDTOKEN; elif \(downloadScript("cf-node-oneclick.sh", "https://raw.githubusercontent.com/anransu983-sketch/dreambox-asbefore/main/packs/sshtty/scripts/cf-node-oneclick.sh")); then nohup env TERM=xterm-256color bash cf-node-oneclick.sh > cf.log 2>&1 < /dev/null & echo $! > cf.pid; echo STARTED; else echo DOWNLOADFAIL; fi"
        case .tune:
            let bwv = bw < 10 ? 1000 : bw
            let innerLaunch: String
            if mode == "full" {
                let inner = "command -v iperf3 >/dev/null 2>&1 || { apt-get update -qq; DEBIAN_FRONTEND=noninteractive apt-get install -y -qq iperf3; }; "
                    + "bash tcpfit.sh tune --role proxy --bw \(bwv); "
                    + "peer=; for p in speedtest.lax12.us.leaseweb.net speedtest.sfo12.us.leaseweb.net speedtest.sea11.us.leaseweb.net speedtest.dal13.us.leaseweb.net; do "
                    + "if timeout 25 iperf3 -c $p -t 2 >/dev/null 2>&1; then peer=$p; break; fi; done; "
                    + "if [ -z \"$peer\" ]; then echo NOPEER-all-public-peers-unavailable; else echo sweep-peer=$peer; "
                    + "bash tcpfit.sh sweep --peer $peer --nominal \(bwv) --yes; "
                    + "rate=$(grep ^RECOMMEND= /var/lib/tcpfit/sweep.result 2>/dev/null | cut -d= -f2); "
                    + "if [ -n \"$rate\" ]; then echo apply-shape=${rate}Mbit; bash tcpfit.sh shape --rate $rate; "
                    + "else echo no-knee-found-skip-shape; fi; fi; echo FULLDONE"
                innerLaunch = "nohup env TCPFIT_NO_TELEMETRY=1 TERM=xterm-256color bash -c '\(inner)' >> tune.log 2>&1 < /dev/null & echo $! > tune.pid; echo STARTED; "
            } else {
                innerLaunch = "nohup env TCPFIT_NO_TELEMETRY=1 TERM=xterm-256color bash tcpfit.sh tune --role proxy --bw \(bwv) >> tune.log 2>&1 < /dev/null & echo $! > tune.pid; echo STARTED; "
            }
            launch = "mkdir -p /var/lib/tcpfit && touch /var/lib/tcpfit/no-telemetry; "
                + "if \(downloadScript("tcpfit.sh", "https://raw.githubusercontent.com/Kylin010/tcpfit/v0.5.9/tcpfit.sh")); then "
                + "if echo \"8331cc40950229a3280ce32406330a85b1a3d21ba398a4db3dc7e25c39783741  tcpfit.sh\" | sha256sum -c - 2>/dev/null | grep -q OK; then "
                + "{ echo '== 调前留底 =='; tc qdisc show 2>/dev/null; ip route show 2>/dev/null | head -5; "
                + "sysctl net.ipv4.tcp_congestion_control net.core.rmem_max net.core.wmem_max 2>/dev/null; "
                + "echo '== 开始调优 =='; } > tune.log; "
                + innerLaunch
                + "else echo BADSHA; fi; else echo DOWNLOADFAIL; fi"
        }
        return oneClickStartCmd(tool.dirName, tool.pidName, launch)
    }

    static func rollbackCmd() -> String {
        "D=\"$(cat \"$HOME/.cache/sshtty/tcpfit.dir\" 2>/dev/null)\"; "
            + "case \"$D\" in /tmp/tmp.*) ;; *) echo NOSCRIPT; exit 0;; esac; "
            + "if [ ! -d \"$D\" ] || [ -L \"$D\" ]; then echo NOSCRIPT; exit 0; fi; "
            + "cd \"$D\" || { echo NOSCRIPT; exit 0; }; "
            + "if [ -f tune.pid ] && kill -0 \"$(cat tune.pid 2>/dev/null)\" 2>/dev/null; then echo BUSY; "
            + "elif [ ! -f tcpfit.sh ] || [ -L tcpfit.sh ]; then echo NOSCRIPT; "
            + "elif echo \"8331cc40950229a3280ce32406330a85b1a3d21ba398a4db3dc7e25c39783741  tcpfit.sh\" | sha256sum -c - 2>/dev/null | grep -q OK; then "
            + "{ echo '== 回滚调优 =='; } >> tune.log; "
            + "nohup env TCPFIT_NO_TELEMETRY=1 TERM=xterm-256color bash tcpfit.sh rollback >> tune.log 2>&1 < /dev/null & echo $! > tune.pid; echo STARTED; "
            + "else echo BADSHA; fi"
    }

    static func killCmd(_ tool: OneClickTool) -> String {
        "D=\"$(cat \"$HOME/.cache/sshtty/\(tool.dirName).dir\" 2>/dev/null)\"; "
            + "case \"$D\" in /tmp/tmp.*) ;; *) echo IDLE; exit 0;; esac; "
            + "if [ -f \"$D/\(tool.pidName)\" ]; then kill \"$(cat \"$D/\(tool.pidName)\" 2>/dev/null)\" 2>/dev/null && echo KILLED || echo IDLE; else echo IDLE; fi"
    }

    private static func oneClickStartCmd(_ tool: String, _ pidName: String,
                                         _ launchBody: String) -> String {
        "BASE=\"$HOME/.cache/sshtty\"; "
            + "[ ! -L \"$BASE\" ] && mkdir -p \"$BASE\" && [ ! -L \"$BASE\" ] && chmod 700 \"$BASE\" "
            + "|| { echo BASEFAIL; exit 0; }; "
            + "PTR=\"$BASE/\(tool).dir\"; "
            + "if [ -f \"$PTR\" ] && [ ! -L \"$PTR\" ]; then D=\"$(cat \"$PTR\" 2>/dev/null)\"; "
            + "case \"$D\" in /tmp/tmp.*) "
            + "if [ -d \"$D\" ] && [ ! -L \"$D\" ] && [ -f \"$D/\(pidName)\" ] "
            + "&& kill -0 \"$(cat \"$D/\(pidName)\" 2>/dev/null)\" 2>/dev/null; "
            + "then echo ALREADY; exit 0; fi;; esac; fi; "
            + "D=\"$(mktemp -d)\" || { echo MKFAIL; exit 0; }; chmod 700 \"$D\"; "
            + "printf '%s' \"$D\" > \"$PTR.tmp.$$\" && mv -f \"$PTR.tmp.$$\" \"$PTR\"; "
            + "cd \"$D\" || { echo CDFAIL; exit 0; }; "
            + launchBody
    }

    static func stateCmd(_ tool: OneClickTool) -> String {
        let middle: String
        let tailBytes: Int
        switch tool {
        case .tq:
            middle = "grep -aoE 'https://tcpquality[.]ibsgss[.]uk/r/[A-Za-z0-9_-]+' \"$D/tq.log\" 2>/dev/null | tail -1; "
            tailBytes = 1500
        case .ecs:
            middle = "grep -aoE '(h)?paste[.]spiritlhl[.]net/#/show/[A-Za-z0-9]+' \"$D/ecs.log\" 2>/dev/null | tail -1; "
            tailBytes = 1500
        case .ipq:
            middle = "grep -aoE 'Report[.]Check[.]Place/ip/[A-Za-z0-9]+[.]svg' \"$D/ipq.log\" 2>/dev/null | tail -1; "
            tailBytes = 1500
        case .nq:
            middle = "grep -aoE 'nodequality[.]com/r/[A-Za-z0-9]+' \"$D/nq.log\" 2>/dev/null | tail -1; "
            tailBytes = 1500
        case .cf:
            middle = "grep -aoE 'https://node-hk[.]suanran9527[.]com/sub/[A-Za-z0-9._-]+' \"$D/cf.log\" 2>/dev/null | tail -1; "
                + "grep -aoE 'vless://[^ ]+' \"$D/cf.log\" 2>/dev/null | tail -1; "
                + "grep -q '找不到 /root/.cf.ini' \"$D/cf.log\" 2>/dev/null && echo NEEDTOKEN; "
            tailBytes = 1500
        case .tune:
            middle = "echo __SYSCTL__; sysctl net.ipv4.tcp_congestion_control net.core.rmem_max net.core.wmem_max 2>/dev/null; "
                + "tc qdisc show 2>/dev/null | head -4; grep ^RECOMMEND= /var/lib/tcpfit/sweep.result 2>/dev/null; "
            tailBytes = 1800
        }
        return "BASE=\"$HOME/.cache/sshtty\"; "
            + "D=\"$(cat \"$BASE/\(tool.dirName).dir\" 2>/dev/null)\"; "
            + "case \"$D\" in /tmp/tmp.*) ;; *) echo IDLE; echo __TAIL__; exit 0;; esac; "
            + "if [ ! -d \"$D\" ] || [ -L \"$D\" ]; then echo IDLE; echo __TAIL__; exit 0; fi; "
            + "if [ -f \"$D/\(tool.pidName)\" ] "
            + "&& kill -0 \"$(cat \"$D/\(tool.pidName)\" 2>/dev/null)\" 2>/dev/null; "
            + "then echo RUNNING; else echo IDLE; fi; "
            + middle
            + "echo __TAIL__; tail -c \(tailBytes) \"$D/\(tool.logName)\" 2>/dev/null"
    }

    static func stripAnsi(_ s: String) -> String {
        var out = s
        for pattern in ["\u{1B}\\[[0-9;?]*[ -/]*[@-~]",
                        "\u{1B}\\][^\u{07}\u{1B}]*(?:\u{07}|\u{1B}\\\\)",
                        "\u{1B}[@-Z\\\\-_]"] {
            out = out.replacingOccurrences(of: pattern, with: "",
                                           options: .regularExpression)
        }
        return out.replacingOccurrences(of: "\r", with: "")
    }

    private static func lastMatch(_ pattern: String, in text: String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return "" }
        let ns = text as NSString
        var found = ""
        re.enumerateMatches(in: text, range: NSRange(location: 0, length: ns.length)) {
            m, _, _ in
            if let m { found = ns.substring(with: m.range) }
        }
        return found
    }

    static func parse(_ tool: OneClickTool, _ r: String) -> OneClickState {
        var st = OneClickState()
        st.running = r.hasPrefix("RUNNING")
        switch tool {
        case .tq:
            st.url = lastMatch("https://tcpquality\\.ibsgss\\.uk/r/[A-Za-z0-9_\\-]+", in: r)
        case .ecs:
            let m = lastMatch("(?:h)?paste\\.spiritlhl\\.net/#/show/([A-Za-z0-9]+)", in: r)
            if let id = m.split(separator: "/").last, !m.isEmpty {
                st.url = "https://paste.spiritlhl.net/#/show/\(id)"
            }
        case .ipq:
            let m = lastMatch("Report\\.Check\\.Place/ip/[A-Za-z0-9]+\\.svg", in: r)
            if !m.isEmpty { st.url = "https://" + m }
        case .nq:
            let m = lastMatch("nodequality\\.com/r/[A-Za-z0-9]+", in: r)
            if !m.isEmpty { st.url = "https://" + m }
        case .cf:
            st.needsToken = r.contains("NEEDTOKEN")
            st.subUrl = lastMatch("https://node-hk\\.suanran9527\\.com/sub/[A-Za-z0-9._-]+", in: r)
            st.vless = lastMatch("vless://[^ \\n]+", in: r)
        case .tune:
            if let i1 = r.range(of: "__SYSCTL__"),
               let i2 = r.range(of: "__TAIL__"), i1.upperBound <= i2.lowerBound {
                st.sysctl = String(r[i1.upperBound..<i2.lowerBound])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        if let idx = r.range(of: "__TAIL__") {
            st.tail = stripAnsi(String(r[idx.upperBound...])
                .trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return st
    }
}

// MARK: - exec 通道（指纹校验在认证前，与终端同一套 TOFU）
enum SshExec {
    /// confirm(fp, isMismatch) 在主线程弹确认；返回是否信任。
    static func run(host: SshHost, command: String, timeoutSec: Int,
                    confirm: @escaping @MainActor (String, Bool) async -> Bool) async throws -> String {
        guard let address = Keychain.get(host.addrKey), !address.isEmpty else {
            throw NSError(domain: "ssh", code: 20, userInfo: [
                NSLocalizedDescriptionKey: "缺少服务器地址，请编辑服务器补全"])
        }
        let attempts = try SshAuth.attempts(host: host)
        var failures: [String] = []
        for attempt in attempts {
            do {
                return try await runOnce(host: host, address: address, auth: attempt.method,
                                         command: command, timeoutSec: timeoutSec,
                                         confirm: confirm)
            } catch let failure as LoginFailure {
                // 只有登录没成功才换认证方式。登录后命令失败不能重试，否则会把命令再跑一遍。
                let reason = SshErrorText.describe(failure.underlying, address: address)
                failures.append("\(attempt.label)：\(reason)")
                if SshErrorText.isFatal(failure.underlying) { break }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw NSError(domain: "ssh", code: (error as NSError).code, userInfo: [
                    NSLocalizedDescriptionKey: SshErrorText.describe(error, address: address)])
            }
        }
        throw NSError(domain: "ssh", code: 22, userInfo: [
            NSLocalizedDescriptionKey: "连接失败：" + failures.joined(separator: "；")])
    }

    private struct LoginFailure: Error {
        let underlying: Error
    }

    private static func runOnce(host: SshHost, address: String,
                                auth: SSHAuthenticationMethod, command: String,
                                timeoutSec: Int,
                                confirm: @escaping @MainActor (String, Bool) async -> Bool) async throws -> String {
        let validator = FingerprintValidator()
        validator.onFingerprint = { fp, blob in
            await SshAuth.tofu(host: host, fp: fp, blob: blob, confirm: confirm)
        }
        let settings = SSHClientSettings(
            host: address, port: host.port,
            authenticationMethod: { auth },
            hostKeyValidator: .custom(validator))
        let client: SSHClient
        do {
            client = try await SSHClient.connect(to: settings)
        } catch {
            if validator.rejected {
                throw NSError(domain: "ssh", code: 21, userInfo: [
                    NSLocalizedDescriptionKey: "主机指纹校验未通过，已在认证前断开"])
            }
            throw LoginFailure(underlying: error)
        }
        do {
            let out = try await withThrowingTaskGroup(of: String.self) { group in
                group.addTask {
                    var stdout = Data()
                    var stderr = Data()
                    let stream = try await client.executeCommandStream(command, inShell: true)
                    for try await chunk in stream {
                        switch chunk {
                        case .stdout(let b):
                            if stdout.count < 1_048_576 {
                                stdout.append(Data(b.readableBytesView.prefix(1_048_576 - stdout.count)))
                            }
                        case .stderr(let b):
                            if stderr.count < 262_144 {
                                stderr.append(Data(b.readableBytesView.prefix(262_144 - stderr.count)))
                            }
                        }
                    }
                    let s = String(decoding: stdout, as: UTF8.self)
                    let e = String(decoding: stderr, as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    return s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !e.isEmpty ? e : s
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(timeoutSec) * 1_000_000_000)
                    throw NSError(domain: "ssh", code: 23, userInfo: [
                        NSLocalizedDescriptionKey: "远端命令超时"])
                }
                let result = try await group.next()!
                group.cancelAll()
                return result
            }
            try? await client.close()
            return out
        } catch {
            try? await client.close()
            throw error
        }
    }
}

// MARK: - 一键工具页
struct OneClickView: View {
    let host: SshHost
    let tool: OneClickTool
    var autostart = false

    @State private var status = "准备中…"
    @State private var state = OneClickState()
    @State private var busy = false
    @State private var confirmStart = false
    @State private var confirmFull = false
    @State private var confirmRollback = false
    @State private var confirmKill = false
    @State private var copied = ""
    @State private var pollTask: Task<Void, Never>?
    @State private var pendingFp: (fp: String, mismatch: Bool)?
    @State private var fpContinuation: CheckedContinuation<Bool, Never>?

    var body: some View {
        ZStack {
            TermBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(tool.title).font(.title2.bold()).foregroundStyle(.white)
                    Text("\(host.name) · \(host.masked)")
                        .font(.caption).foregroundStyle(TermTheme.sub)
                    Text(tool.sub).font(.caption).foregroundStyle(TermTheme.sub)
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 8) {
                            if state.running || busy {
                                ProgressView().tint(TermTheme.neon)
                            }
                            Text(status).font(.subheadline).foregroundStyle(.white)
                        }
                        if !state.sysctl.isEmpty {
                            Text(state.sysctl).font(.caption.monospaced())
                                .foregroundStyle(Color(red: 0.42, green: 0.94, blue: 0.72))
                                .textSelection(.enabled)
                        }
                        if !state.url.isEmpty {
                            linkBox(state.url, openTitle: "打开报告")
                        }
                        if !state.subUrl.isEmpty {
                            linkBox(state.subUrl, openTitle: nil)
                            HStack(spacing: 10) {
                                miniButton("📥 尝试用 Clash 导入") {
                                    let clash = state.subUrl
                                        + (state.subUrl.contains("?") ? "&" : "?") + "format=clash"
                                    if let enc = clash.addingPercentEncoding(
                                        withAllowedCharacters: .alphanumerics),
                                       let url = URL(string: "clash://install-config?url=\(enc)") {
                                        UIApplication.shared.open(url)
                                    }
                                }
                                miniButton(copied == "sub" ? "已复制" : "复制订阅") {
                                    UIPasteboard.general.string = state.subUrl
                                    copied = "sub"
                                }
                            }
                            Text("琳终端没有梦盒宿主，不能自动导入；复制订阅粘贴到梦盒或代理 App 即可，上面的按钮只是尝试唤起本机 Clash 类 App。")
                                .font(.caption2).foregroundStyle(TermTheme.sub)
                        }
                        if !state.vless.isEmpty {
                            linkBox(state.vless, openTitle: nil)
                            miniButton(copied == "vless" ? "已复制" : "复制节点链接") {
                                UIPasteboard.general.string = state.vless
                                copied = "vless"
                            }
                        }
                        if !state.tail.isEmpty {
                            ScrollView {
                                Text(state.tail)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(Color(red: 0.92, green: 0.96, blue: 1.0))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                            .frame(maxHeight: 280)
                            .padding(10)
                            .background(Color(red: 0.04, green: 0.07, blue: 0.16),
                                        in: RoundedRectangle(cornerRadius: 10))
                        }
                        buttons
                    }
                    .padding(16)
                    .termCard()
                }
                .padding(18)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle(tool.title)
        .navigationBarTitleDisplayMode(.inline)
        .termNavBar()
        .onAppear {
            if autostart {
                status = "点下面按钮开始（会在服务器上下载并运行脚本）"
                confirmStart = true
            } else {
                status = "正在读取状态…"
            }
            startPolling()
        }
        .onDisappear { pollTask?.cancel(); pollTask = nil }
        .alert("在服务器上运行脚本？", isPresented: $confirmStart) {
            Button("开始") { Task { await start(mode: "") } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将通过 SSH 在「\(host.name)」上下载并运行\(tool.title)脚本（脱离会话运行，关掉本页也不中断）。确认继续？")
        }
        .alert("完整版调优？", isPresented: $confirmFull) {
            Button("开始完整版") { Task { await start(mode: "full") } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("完整版 = 基础调优＋sweep 找限速器拐点＋按拐点整形（整张网卡）。约十几分钟，1000M 档约烧 16GB 流量。继续？")
        }
        .alert("回滚调优？", isPresented: $confirmRollback) {
            Button("回滚") { Task { await rollback() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("把这台服务器回滚到调优前的网络参数？")
        }
        .alert("停止远端任务？", isPresented: $confirmKill) {
            Button("停止", role: .destructive) { Task { await killRemote() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将通过 SSH 杀掉服务器上正在跑的\(tool.title)进程。")
        }
        .alert(pendingFp?.mismatch == true ? "⚠️ 主机指纹已变化" : "首次连接 · 主机指纹",
               isPresented: Binding(
                get: { pendingFp != nil },
                set: { if !$0 { answerFp(false) } })) {
            Button("信任并继续") { answerFp(true) }
            Button("取消", role: .cancel) { answerFp(false) }
        } message: {
            Text(pendingFp?.mismatch == true
                 ? "记录的指纹与现在不一致，指纹校验在认证之前完成，凭据还没发出去。\n现在：\(pendingFp?.fp ?? "")\n若服务器确实换过密钥，再信任新指纹。"
                 : "指纹校验在认证之前完成，密码/私钥还没发出去。\n\(pendingFp?.fp ?? "")\n确认是你的服务器再信任，之后指纹变化会直接拒绝。")
        }
    }

    private var buttons: some View {
        VStack(alignment: .leading, spacing: 10) {
            if tool == .tune {
                HStack(spacing: 10) {
                    GradientOvalButton(title: "完整版调优", disabled: busy) {
                        confirmFull = true
                    }
                    miniButton("基础调优") { confirmStart = true }
                }
                HStack(spacing: 10) {
                    miniButton("回滚调优", danger: true) { confirmRollback = true }
                    miniButton("刷新") { Task { await pollOnce() } }
                }
            } else {
                HStack(spacing: 10) {
                    GradientOvalButton(title: tool.startLabel, disabled: busy) {
                        confirmStart = true
                    }
                    miniButton("刷新") { Task { await pollOnce() } }
                }
            }
            if state.running {
                miniButton("停止远端任务", danger: true) { confirmKill = true }
            }
        }
    }

    private func linkBox(_ url: String, openTitle: String?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(url).font(.subheadline)
                .foregroundStyle(Color(red: 0.42, green: 0.94, blue: 0.72))
                .textSelection(.enabled)
            HStack(spacing: 10) {
                miniButton(copied == url ? "已复制" : "复制链接") {
                    UIPasteboard.general.string = url
                    copied = url
                }
                if let openTitle, let u = URL(string: url) {
                    miniButton(openTitle) { UIApplication.shared.open(u) }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(red: 0.04, green: 0.07, blue: 0.16),
                    in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10)
            .stroke(TermTheme.neon.opacity(0.35), lineWidth: 1))
    }

    private func miniButton(_ title: String, danger: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.subheadline)
            .foregroundStyle(danger ? Color(red: 0.99, green: 0.64, blue: 0.71)
                             : Color(red: 0.86, green: 0.92, blue: 1.0))
            .padding(.horizontal, 18).padding(.vertical, 10)
            .background(TermTheme.cardTop, in: Ellipse())
            .overlay(Ellipse().stroke(
                danger ? Color(red: 0.98, green: 0.44, blue: 0.52).opacity(0.55)
                       : TermTheme.neon.opacity(0.4), lineWidth: 1.2))
            .buttonStyle(.plain)
            .disabled(busy)
    }

    @MainActor
    private func confirmFp(_ fp: String, _ mismatch: Bool) async -> Bool {
        await withCheckedContinuation { cont in
            fpContinuation = cont
            pendingFp = (fp, mismatch)
        }
    }
    private func answerFp(_ trust: Bool) {
        pendingFp = nil
        fpContinuation?.resume(returning: trust)
        fpContinuation = nil
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task {
            await pollOnce()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if Task.isCancelled { break }
                if !state.running && !busy { break }
                await pollOnce()
            }
        }
    }

    @MainActor
    private func pollOnce() async {
        do {
            let r = try await SshExec.run(
                host: host, command: OneClickEngine.stateCmd(tool),
                timeoutSec: 30, confirm: confirmFp)
            state = OneClickEngine.parse(tool, r)
            if state.needsToken {
                status = "这台机上还没有 /root/.cf.ini（Cloudflare API token）。先在终端里把 token 写进 /root/.cf.ini（600 权限），再点开始。token 不要发到聊天里。"
            } else if !state.url.isEmpty {
                status = state.running ? "还在跑，但报告链接已生成：" : tool.doneUrlText
            } else if state.running {
                status = tool.runningText
            } else if !state.tail.isEmpty || !state.subUrl.isEmpty {
                status = tool.doneText
            } else if !busy {
                status = tool.idleText
            }
        } catch {
            status = "读取失败：\(error.localizedDescription)"
        }
    }

    @MainActor
    private func start(mode: String) async {
        guard !busy else { return }
        busy = true
        status = tool == .tune ? "正在启动调优（先验脚本哈希）…" : "正在启动…"
        defer { busy = false }
        do {
            let r = try await SshExec.run(
                host: host,
                command: OneClickEngine.startCmd(tool, bw: host.bw, mode: mode),
                timeoutSec: 90, confirm: confirmFp)
            if r.contains("NEEDTOKEN") {
                status = "这台机上还没有 /root/.cf.ini（Cloudflare API token）。先在终端里把 token 写进 /root/.cf.ini（600 权限），再点开始。token 不要发到聊天里。"
            } else if r.contains("BADSHA") {
                status = "⛔ 脚本哈希对不上，已停手不跑（下载可能被劫持/损坏）。"
            } else if r.contains("STARTED") {
                status = tool == .tune
                    ? (mode == "full"
                       ? "已启动完整版调优（\(host.bw)Mbps 档）：基础→sweep→整形，约十几分钟，页面会自动刷新进度…"
                       : "已按 \(host.bw)Mbps 启动调优，约 1 分钟…")
                    : "已启动，\(tool.runningText)"
            } else if r.contains("ALREADY") {
                status = "⏳ 已经在跑了，看下面进度"
            } else if r.contains("DOWNLOADFAIL") {
                status = "脚本下载失败（服务器连不上下载源或文件校验不过），没有启动。可以再点一次开始。"
            } else {
                status = "启动命令没有生效（服务器回话：\(r.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "空" : r.trimmingCharacters(in: .whitespacesAndNewlines))）。可以再点一次开始按钮。"
            }
            startPolling()
        } catch {
            status = "启动失败：\(error.localizedDescription)"
        }
    }

    @MainActor
    private func rollback() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let r = try await SshExec.run(
                host: host, command: OneClickEngine.rollbackCmd(),
                timeoutSec: 60, confirm: confirmFp)
            if r.contains("BUSY") {
                status = "有任务在执行中，等它结束再回滚。"
            } else if r.contains("NOSCRIPT") {
                status = "这台还没下载过调优脚本，无需回滚。"
            } else if r.contains("BADSHA") {
                status = "⛔ 脚本哈希对不上，已停手。"
            } else if r.contains("STARTED") {
                status = "回滚已启动…"
                startPolling()
            } else {
                status = "回滚命令没有生效（服务器回话：\(r.trimmingCharacters(in: .whitespacesAndNewlines))）。"
            }
        } catch {
            status = "回滚失败：\(error.localizedDescription)"
        }
    }

    @MainActor
    private func killRemote() async {
        do {
            let r = try await SshExec.run(
                host: host, command: OneClickEngine.killCmd(tool),
                timeoutSec: 30, confirm: confirmFp)
            status = r.contains("KILLED") ? "已停止远端任务。" : "远端没有在跑的任务。"
            await pollOnce()
        } catch {
            status = "停止失败：\(error.localizedDescription)"
        }
    }
}
