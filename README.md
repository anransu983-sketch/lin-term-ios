# 琳终端 iOS (LinTerm)

独立 SSH 终端 App「琳终端」的 iOS 源码，bundle id `com.suanran.linterm`。

- 2026-12-24 自私有仓 `lin-ios` 拆出，基线为该仓 main `591b00b94830e2de275dac0a53a45f4d0bfe9c5e`（琳 0.10.27 合并提交），拆仓时琳终端版本为 1.1.1 (3)，功能与版本号均未改动。
- 与琳本体零代码耦合：不含 Lin / LinWidget / Shared，不依赖 VLCKit / MPVKit；Swift 依赖只有 SwiftTerm（pin commit，见 `project.yml`）。
- SSH 连接与认证、私钥解析、迁移包读写在 Rust 内核 `core/`（SSH 协议用 russh，版本锁在 `core/Cargo.lock`），经 UniFFI 供 Swift 调用，转接代码在 `LinTerm/SshCore.swift`。界面、钥匙串和指纹信任记录仍在 Swift。
- 内核测试：`cargo test --manifest-path core/Cargo.toml`，需要本机有 `/usr/sbin/sshd`、`ssh-keygen` 和 `openssl`。
- 首次构建先装 [Rust](https://rustup.rs)，运行 `core/build-ios.sh`（改了 `core/` 之后也要重跑；用模拟器则加参数 `sim`）。
- 工程由 XcodeGen 生成：`brew install xcodegen && xcodegen generate`，然后用 Xcode 打开 `LinTerm.xcodeproj`。
- App 图标以 `LinTerm/Assets.xcassets/AppIcon.appiconset/icon-1024.png.b64` 文本形式存放，CI 构建前自动还原；本地构建前先运行：
  `python3 -c "import base64,pathlib; p=pathlib.Path('LinTerm/Assets.xcassets/AppIcon.appiconset/icon-1024.png'); p.write_bytes(base64.b64decode(pathlib.Path(str(p)+'.b64').read_text()))"`
- CI（`.github/workflows/build-lin-term-ios.yml`）在 push 到 main 时构建未签名 IPA artifact；安装用自己的证书签名后装机。
- 应用内更新检查仍读公开仓 `lin-ios-releases` 的 `terminal-version.json`，发版 IPA 与 BariStore 源 `apps.json` 也仍在该仓，本仓只放源码。
- 服务器凭据只存本机 Keychain（service `com.suanran.linterm.tokens`），源码与仓库不含任何服务器密码、私钥或令牌。
- 1.1.2 (4)：RSA 私钥改用 rsa-sha2-256/512 登录（`RsaSha2.swift`，Citadel 自带的只有 SHA-1）；支持 OpenSSH 格式的 ECDSA 私钥；连接失败时把每次尝试的完整原因写进终端屏幕；一键工具登录成功后命令失败，不再换认证方式重跑。
- 1.2.0 (5)：界面改版。背景有奶油、纯黑、浅粉、抹茶四种，脚本页排版有宫格、舞台、清单三种，右上角调色盘分开切换（`TermLook.swift`）；脚本单独一页，每个脚本各自选 VPS，点大图标直接跑、点小仓鼠看结果（`ScriptsPage.swift`、`ScriptRunner.swift`）；可以添加自己的脚本。自定义脚本只存本机，不进迁移包。
