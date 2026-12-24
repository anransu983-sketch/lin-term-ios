import re
p='LinTerm/LinTermApp.swift'; s=open(p).read()
s=s.replace("struct LinTermApp: App {\n","struct LinTermApp: App {\n    init() { CheckSeed.run() }\n",1)
s+='''
enum CheckSeed {
    static func run() {
        let env = ProcessInfo.processInfo.environment
        guard env["RESET"] == "1" else { return }
        UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier!)
        let key = (try? String(contentsOfFile: "/tmp/sshd/client", encoding: .utf8)) ?? ""
        let user = (try? String(contentsOfFile: "/tmp/sshd/user", encoding: .utf8)) ?? ""
        let hosts = ["东京 01", "洛杉矶 02", "法兰克福 03", "新加坡 04"].enumerated().map {
            SshHost(id: "h\\($0.offset)", name: $0.element, user: user, port: 2222, useKey: true)
        }
        for host in hosts {
            Keychain.set("127.0.0.1", for: host.addrKey)
            Keychain.set(key, for: host.secretKey)
        }
        UserDefaults.standard.set(try! JSONEncoder().encode(hosts), forKey: "lin.ssh.hosts")
        let scripts = [
            CustomScript(id: "c1", name: "更新系统", command: "echo begin\\nsleep 9\\necho all done", icon: "ico-tune"),
            CustomScript(id: "c2", name: "长任务", command: "echo long\\nsleep 300", icon: "ico-edit"),
            CustomScript(id: "c3", name: "会出错", command: "echo bad\\nexit 3", icon: "ico-nq")]
        UserDefaults.standard.set(try! JSONEncoder().encode(scripts), forKey: "linterm.customScripts")
        if env["FX"] != "1" { TermFx.shared.saved.scene.mode = .none }
        if let json = env["FXJSON"] { TermFx.shared.saved.scene = try! JSONDecoder().decode(FxScene.self, from: Data(json.utf8)) }
        if env["LOUD"] == "1" { TermFx.shared.saved.loud = true }
        if let skin = env["SKIN"] { TermLook.shared.skin = TermSkin(rawValue: skin)! }
        if let file = env["STATUS"] {
            Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                let fx = TermFx.shared
                try? "status=\\(fx.status) covered=\\(fx.covered) panel=\\(fx.panelOpen) catalog=\\(fx.catalog?.rainCount ?? 0)/\\(fx.catalog?.fireCount ?? 0) cards=\\(fx.cards.count)".write(toFile: file, atomically: true, encoding: .utf8)
            }
        }
    }
}
'''
open(p,'w').write(s)
p='project.yml'; s=open(p).read()
s=s.replace("schemes:\n","""  UITests:
    type: bundle.ui-testing
    platform: iOS
    sources: [UITests]
    dependencies:
      - target: LinTerm
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: com.suanran.linterm.uitests
        GENERATE_INFOPLIST_FILE: YES
        TEST_TARGET_NAME: LinTerm
schemes:
""").replace("""    run:
      config: Release
""","""    run:
      config: Release
    test:
      config: Debug
      targets: [UITests]
""").replace("        CODE_SIGNING_ALLOWED: NO\n        CODE_SIGNING_REQUIRED: NO\n",'        CODE_SIGN_IDENTITY: "-"\n')
open(p,'w').write(s)
# 持续动画会让 XCUITest 一直等不到空闲，检查时停掉
def sub(p,a,b):
    s=open(p).read(); assert a in s,a; open(p,'w').write(s.replace(a,b))
L='LinTerm/TermLook.swift'
sub(L,'paused: reduceMotion || scenePhase != .active)','paused: true)')
sub(L,'                guard !reduceMotion else { return }\n                while !Task','                guard reduceMotion else { return }\n                while !Task')
sub(L,'        if active {\n            phaseAnimator','        if active && active != active {\n            phaseAnimator')
sub(L,'while !reduceMotion {','while reduceMotion {')
sub('LinTerm/ScriptsPage.swift','.onAppear { spinning = true }','')
sub('LinTerm/Terminal118.swift','@State private var showFx = false','@State private var showFx = ProcessInfo.processInfo.environment["PANEL"] == "1"')
sub('LinTerm/Terminal118.swift','@State private var terminal: SshHost?','@State private var terminal: SshHost? = ProcessInfo.processInfo.environment["TERMINAL"] == "1" ? SshHostStore.shared.hosts.first : nil')
sub('LinTerm/Terminal118.swift','.onAppear { turning = true }','')
