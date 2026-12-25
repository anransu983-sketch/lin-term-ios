import SwiftUI
import UIKit

// MARK: - 脚本运行/结果页
struct OneClickView: View {
    let host: SshHost
    let script: TermScript
    /// true：进页就跑（点大图标）；false：只看结果（点小仓鼠）。
    var autostart = false

    @ObservedObject private var runner = ScriptRunner.shared
    @State private var opened = false
    @State private var confirmStart = false
    @State private var confirmFull = false
    @State private var confirmRollback = false
    @StateObject private var copied = CopiedHint()

    private var job: ScriptRunner.Job { runner.job(script, on: host) }
    private var active: Bool { job.busy || job.state.running }

    var body: some View {
        ZStack {
            TermBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    explanation
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 8) {
                            if active { ProgressView().tint(TermTheme.accent) }
                            Text(job.message).font(.subheadline)
                                .foregroundStyle(TermTheme.text)
                        }
                        results
                        buttons
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .termCard()
                }
                .padding(16)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle(script.name)
        .navigationBarTitleDisplayMode(.inline)
        .termNavBar()
        .onAppear {
            runner.opened(script, on: host)
            guard !opened else { return }
            opened = true
            // 已经在跑就只看进度，不重复启动。
            if autostart, ScriptStore.shared.status(script, on: host) != .running {
                runner.start(script, on: host)
            } else {
                runner.refresh(script, on: host)
            }
        }
        .onDisappear { runner.closed(script, on: host) }
        .alert("开始基础调优？", isPresented: $confirmStart) {
            Button("开始") { runner.start(script, on: host) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将在「\(host.displayName)」上下载并运行调优脚本，修改网络参数。之后可以回滚。")
        }
        .alert("完整版调优？", isPresented: $confirmFull) {
            Button("开始完整版") { runner.start(script, on: host, mode: "full") }
            Button("取消", role: .cancel) {}
        } message: {
            Text("完整版 = 基础调优＋sweep 找限速器拐点＋按拐点整形（整张网卡）。约十几分钟，1000M 档约烧 16GB 流量。继续？")
        }
        .alert("回滚调优？", isPresented: $confirmRollback) {
            Button("回滚") { runner.rollback(on: host) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("把这台服务器回滚到调优前的网络参数？")
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            HamImage(name: script.icon, width: 84, height: 76)
                .bouncing(active)
            VStack(alignment: .leading, spacing: 4) {
                Text(script.name).font(.title2.bold()).foregroundStyle(TermTheme.text)
                Text(host.displayName).font(.subheadline).foregroundStyle(TermTheme.sub)
                if !script.needsChoice, let duration = script.duration {
                    Text(duration).font(.footnote).foregroundStyle(TermTheme.sub)
                }
            }
        }
    }

    @ViewBuilder
    private var explanation: some View {
        switch script {
        case .tool(let tool):
            Text(tool.sub).font(.footnote).foregroundStyle(TermTheme.sub)
        case .custom(let custom):
            Text(custom.command).font(.footnote.monospaced())
                .foregroundStyle(TermTheme.sub)
                .lineLimit(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(TermTheme.control, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    @ViewBuilder
    private var results: some View {
        let state = job.state
        if !state.sysctl.isEmpty {
            Text(state.sysctl).font(.caption.monospaced())
                .foregroundStyle(TermTheme.ok)
                .textSelection(.enabled)
        }
        if !state.url.isEmpty {
            linkBox(state.url, openTitle: "打开报告")
        }
        if !state.subUrl.isEmpty {
            linkBox(state.subUrl, openTitle: nil)
            MiniButton(title: "尝试用 Clash 导入") {
                let clash = state.subUrl
                    + (state.subUrl.contains("?") ? "&" : "?") + "format=clash"
                if let encoded = clash.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
                   let url = URL(string: "clash://install-config?url=\(encoded)") {
                    UIApplication.shared.open(url)
                }
            }
            Text("琳终端不能自动导入节点；复制订阅粘贴到梦盒或代理 App 即可，上面的按钮只是尝试唤起本机 Clash 类 App。")
                .font(.caption).foregroundStyle(TermTheme.sub)
        }
        if !state.vless.isEmpty {
            linkBox(state.vless, openTitle: nil)
        }
        if !state.tail.isEmpty {
            // 输出短就按内容高度，长了再固定高度滚动。
            ScrollView {
                Text(state.tail)
                    .font(.caption.monospaced())
                    .foregroundStyle(TermDark.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .defaultScrollAnchor(.bottom)
            .frame(height: state.tail.split(separator: "\n", omittingEmptySubsequences: false).count > 6
                   || state.tail.count > 240 ? 280 : 130)
            .padding(12)
            .background(TermDark.bg, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    @ViewBuilder
    private var buttons: some View {
        if job.countdown > 0 {
            MiniButton(title: "取消", danger: true) { runner.cancelCountdown(script, on: host) }
        } else if job.state.running {
            HStack(spacing: 10) {
                MiniButton(title: "停止", danger: true) { runner.stop(script, on: host) }
                MiniButton(title: "刷新") { runner.refresh(script, on: host) }
            }
            .disabled(job.busy)
        } else if script == .tool(.tune) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    GoButton(title: "基础调优", disabled: job.busy) { confirmStart = true }
                    MiniButton(title: "完整版调优") { confirmFull = true }
                }
                HStack(spacing: 10) {
                    MiniButton(title: "回滚调优", danger: true) { confirmRollback = true }
                    MiniButton(title: "刷新") { runner.refresh(script, on: host) }
                }
            }
            .disabled(job.busy)
        } else {
            HStack(spacing: 10) {
                GoButton(title: job.state.tail.isEmpty ? "开始跑" : "再跑一次",
                         disabled: job.busy) { runner.start(script, on: host) }
                MiniButton(title: "刷新") { runner.refresh(script, on: host) }
            }
            .disabled(job.busy)
        }
    }

    private func linkBox(_ url: String, openTitle: String?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(url).font(.footnote)
                .foregroundStyle(TermTheme.accent)
                .textSelection(.enabled)
            HStack(spacing: 10) {
                MiniButton(title: copied.key == url ? "已复制" : "复制链接") {
                    UIPasteboard.general.string = url
                    copied.show(url)
                }
                if let openTitle, let link = URL(string: url) {
                    MiniButton(title: openTitle) { UIApplication.shared.open(link) }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(TermTheme.control, in: RoundedRectangle(cornerRadius: 14))
    }
}

/// 跑脚本时的指纹确认；挂在最外层，离开结果页也能弹出来。
struct FingerprintAlert: ViewModifier {
    @ObservedObject private var prompter = FingerprintPrompter.shared
    func body(content: Content) -> some View {
        let request = prompter.current
        content.alert(
            request?.mismatch == true ? "⚠️ 主机指纹已变化" : "首次连接 · 主机指纹",
            isPresented: Binding(get: { prompter.current != nil }, set: { _ in }),
            presenting: request
        ) { _ in
            Button("信任并继续") { prompter.answer(true) }
            Button("取消", role: .cancel) { prompter.answer(false) }
        } message: { request in
            Text(request.mismatch
                 ? "「\(request.hostName)」记录的指纹与现在不一致，指纹校验在认证之前完成，凭据还没发出去。\n现在：\(request.fingerprint)\n若服务器确实换过密钥，再信任新指纹。"
                 : "「\(request.hostName)」的指纹校验在认证之前完成，密码/私钥还没发出去。\n\(request.fingerprint)\n确认是你的服务器再信任，之后指纹变化会直接拒绝。")
        }
    }
}
