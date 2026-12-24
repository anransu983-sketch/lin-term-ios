import SwiftUI

// 琳终端：从琳拆出的独立 SSH 终端 App（1.0.0）。
// 打开即服务器列表，功能与 0.10.22 琳内终端一致；无小组件、
// 无 App Group、无灵动岛，签名权益最小化，方便 UDID 证书签名。

@main
struct LinTermApp: App {
    var body: some Scene {
        WindowGroup {
            NavigationStack {
                SshTerminalListView()
            }
            .tint(Color(red: 0.18, green: 0.90, blue: 1.0))
            .preferredColorScheme(.dark)
            .task { await TermUpdateCheck.shared.check() }
            .alert("有新版本", isPresented: Binding(
                get: { TermUpdateCheck.shared.pending != nil },
                set: { if !$0 { TermUpdateCheck.shared.pending = nil } }
            )) {
                if let u = TermUpdateCheck.shared.pending {
                    Button("下载 IPA") {
                        if let url = URL(string: u.ipaURL) {
                            UIApplication.shared.open(url)
                        }
                        TermUpdateCheck.shared.pending = nil
                    }
                }
                Button("稍后", role: .cancel) { TermUpdateCheck.shared.pending = nil }
            } message: {
                if let u = TermUpdateCheck.shared.pending {
                    Text("琳终端 \(u.version) (build \(u.build)) 已发布。\n\(u.notes)")
                }
            }
        }
    }
}

/// 应用内更新检查：读发版仓 terminal-version.json，有新版才提示。
/// 拉不到或已是最新就静默，不显示假状态。
@MainActor
final class TermUpdateCheck: ObservableObject {
    static let shared = TermUpdateCheck()
    struct Update { let version: String; let build: Int; let notes: String; let ipaURL: String }
    @Published var pending: Update?

    private struct Manifest: Decodable {
        let version: String
        let build: Int
        let notes: String?
        let ipa_url: String
    }

    func check() async {
        guard pending == nil,
              let url = URL(string: "https://raw.githubusercontent.com/anransu983-sketch/lin-ios-releases/main/terminal-version.json")
        else { return }
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 15
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let m = try? JSONDecoder().decode(Manifest.self, from: data)
        else { return }
        let curBuild = Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0
        if m.build > curBuild {
            pending = Update(version: m.version, build: m.build,
                             notes: m.notes ?? "", ipaURL: m.ipa_url)
        }
    }
}
