import Foundation

// MARK: - 一键测试/管理（移植梦盒 sshtty v22 SshTermPackEntry 的 exec 通道）
// 远端命令与解析逻辑照源码原文：脱离会话 nohup 跑、pidfile 判存活、
// 状态轮询读日志尾、报告链接机器原文提取、日志洗 ANSI 颜色码。
// 指纹 TOFU 与终端同一套：指纹确认在认证前，变化拒绝（可确认信任新指纹）。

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
        case .tq: return "TcpQuality 完整脚本（--all）：三网回程＋教育网＋国际互联＋单线程测速，全套跑完通常十几分钟。在服务器上脱离会话运行，关掉本页也不中断，回来点小仓鼠继续看。"
        case .ecs: return "融合怪完全体（顺序测试）：系统信息＋CPU/硬盘＋流媒体解锁＋三网回程，全套平均约 7 分钟。在服务器上脱离会话运行，关掉本页也不中断，回来点小仓鼠继续看。"
        case .ipq: return "IP 质量体检（完整版）：IP 归属/风险评分/流媒体解锁/黑名单全测，约 2–3 分钟。报告默认给 IP 打码。在服务器上脱离会话运行，关掉本页也不中断。"
        case .nq: return "NodeQuality 全家桶：硬件检测＋IP 质量＋网络质量＋回程路由四合一，在沙箱里跑、测完自动清理不留痕，全套约 5–15 分钟。注意：它内部跑的 IP 质量结果只进 NQ 报告页，IP 本身在报告里是完整展示的，公开发帖前留意。"
        case .cf: return "一键给这台机套 Cloudflare 自动出节点，不做反代：CF 橙云 DNS（只 node-hk）+ SSL 严格 + 证书，再装 Xray 出 VLESS+WS 节点（走 CF、443），全自动约 2–3 分钟。机上要先有 /root/.cf.ini（Cloudflare API token），没有会直接停手提示。跑完给出节点订阅与节点链接，可复制后粘贴到梦盒或代理 App 导入。"
        case .tune: return "Tcpfit 调优（已审计版 v0.5.9，下载先验哈希、关遥测）。基础：只写 sysctl＋initcwnd 按套餐带宽算缓冲，约 1 分钟。完整版：基础＋sweep 实测限速器拐点＋按拐点给整张网卡整形，约十几分钟，1000M 档约烧 16GB 流量；对端自动挑美西公共节点。调前留底在日志开头；效果不好可一键回滚到调优前。"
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
        case .tq: return "还没有跑过 TQ，或上次的日志已被清理。点“开始跑”。"
        case .ecs: return "还没有跑过融合怪，或上次的日志已被清理。点“开始跑”。"
        case .ipq: return "还没有跑过 IP 体检，或上次的日志已被清理。点“开始跑”。"
        case .nq: return "还没有跑过 NodeQuality，或上次的日志已被清理。点“开始跑”。"
        case .cf: return "还没有跑过一键 CF，或上次的日志已被清理。点“开始跑”。"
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
    /// 只有自定义脚本会记退出码。
    var exitCode: Int?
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

    // 自定义脚本：命令经 base64 写成文件再跑，内容里的引号、换行都不用转义。
    // setsid 让它自成一个进程组，停止时子进程一起停。
    static func startCmd(_ script: CustomScript) -> String {
        let text = script.command.replacingOccurrences(of: "\r\n", with: "\n")
        let encoded = Data((text + "\n").utf8).base64EncodedString()
        return oneClickStartCmd(script.dirName, "run.pid",
            "if printf '%s' '\(encoded)' | base64 -d > run.sh && [ -s run.sh ]; then "
                + "if command -v setsid >/dev/null 2>&1; then G=setsid; else G=env; fi; "
                + "nohup $G env TERM=xterm-256color bash -c 'bash run.sh; echo $? > exit.code' "
                + "> run.log 2>&1 < /dev/null & echo $! > run.pid; echo STARTED; "
                + "else echo WRITEFAIL; fi")
    }

    static func stateCmd(_ script: CustomScript) -> String {
        stateCmd(dir: script.dirName, pid: "run.pid", log: "run.log", tailBytes: 4000,
                 middle: "echo \"__EXIT__$(cat \"$D/exit.code\" 2>/dev/null)\"; ")
    }

    static func killCmd(_ script: CustomScript) -> String {
        "D=\"$(cat \"$HOME/.cache/sshtty/\(script.dirName).dir\" 2>/dev/null)\"; "
            + "case \"$D\" in /tmp/tmp.*) ;; *) echo IDLE; exit 0;; esac; "
            + "P=\"$(cat \"$D/run.pid\" 2>/dev/null)\"; "
            + "case \"$P\" in ''|*[!0-9]*) echo IDLE; exit 0;; esac; "
            + "kill -TERM \"-$P\" 2>/dev/null || kill \"$P\" 2>/dev/null "
            + "&& echo KILLED || echo IDLE"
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
        return stateCmd(dir: tool.dirName, pid: tool.pidName, log: tool.logName,
                        tailBytes: tailBytes, middle: middle)
    }

    private static func stateCmd(dir: String, pid: String, log: String,
                                 tailBytes: Int, middle: String) -> String {
        "BASE=\"$HOME/.cache/sshtty\"; "
            + "D=\"$(cat \"$BASE/\(dir).dir\" 2>/dev/null)\"; "
            + "case \"$D\" in /tmp/tmp.*) ;; *) echo IDLE; echo __TAIL__; exit 0;; esac; "
            + "if [ ! -d \"$D\" ] || [ -L \"$D\" ]; then echo IDLE; echo __TAIL__; exit 0; fi; "
            + "if [ -f \"$D/\(pid)\" ] "
            + "&& kill -0 \"$(cat \"$D/\(pid)\" 2>/dev/null)\" 2>/dev/null; "
            + "then echo RUNNING; else echo IDLE; fi; "
            + middle
            + "echo __TAIL__; tail -c \(tailBytes) \"$D/\(log)\" 2>/dev/null"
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

    static func parse(_ script: CustomScript, _ r: String) -> OneClickState {
        var st = OneClickState()
        st.running = r.hasPrefix("RUNNING")
        // 只看 __TAIL__ 之前的部分，脚本自己的输出不会被当成退出码。
        let head = r.range(of: "__TAIL__").map { String(r[..<$0.lowerBound]) } ?? r
        if let mark = head.range(of: "__EXIT__") {
            st.exitCode = Int(head[mark.upperBound...]
                .trimmingCharacters(in: .whitespacesAndNewlines))
        }
        // 退出码已写出就是跑完了；没有 init 回收进程的容器里 kill -0 仍会成功。
        if st.exitCode != nil { st.running = false }
        st.tail = tail(of: r)
        return st
    }

    private static func tail(of r: String) -> String {
        guard let mark = r.range(of: "__TAIL__") else { return "" }
        return stripAnsi(String(r[mark.upperBound...])
            .trimmingCharacters(in: .whitespacesAndNewlines))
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
        st.tail = tail(of: r)
        return st
    }
}

/// 自己添加的脚本。
struct CustomScript: Codable, Identifiable, Hashable {
    var id = UUID().uuidString
    var name: String
    var command: String
    var icon: String
    /// 服务器上的目录名；id 只留字母数字和横线，拼进命令才安全。
    var dirName: String {
        "custom-" + id.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }
}
