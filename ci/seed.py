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
