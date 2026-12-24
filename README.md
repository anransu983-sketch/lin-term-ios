# 琳终端 iOS (LinTerm)

独立 SSH 终端 App「琳终端」的 iOS 源码，bundle id `com.suanran.linterm`。

- 2026-12-24 自私有仓 `lin-ios` 拆出，基线为该仓 main `591b00b94830e2de275dac0a53a45f4d0bfe9c5e`（琳 0.10.27 合并提交），拆仓时琳终端版本为 1.1.1 (3)，功能与版本号均未改动。
- 与琳本体零代码耦合：不含 Lin / LinWidget / Shared，不依赖 VLCKit / MPVKit；依赖只有 SwiftTerm 与 Citadel（均 pin commit，见 `project.yml`）。
- 工程由 XcodeGen 生成：`brew install xcodegen && xcodegen generate`，然后用 Xcode 打开 `LinTerm.xcodeproj`。
- App 图标以 `LinTerm/Assets.xcassets/AppIcon.appiconset/icon-1024.png.b64` 文本形式存放，CI 构建前自动还原；本地构建前先运行：
  `python3 -c "import base64,pathlib; p=pathlib.Path('LinTerm/Assets.xcassets/AppIcon.appiconset/icon-1024.png'); p.write_bytes(base64.b64decode(pathlib.Path(str(p)+'.b64').read_text()))"`
- CI（`.github/workflows/build-lin-term-ios.yml`）在 push 到 main 时构建未签名 IPA artifact；安装用自己的证书签名后装机。
- 应用内更新检查仍读公开仓 `lin-ios-releases` 的 `terminal-version.json`，发版 IPA 与 BariStore 源 `apps.json` 也仍在该仓，本仓只放源码。
- 服务器凭据只存本机 Keychain（service `com.suanran.linterm.tokens`），源码与仓库不含任何服务器密码、私钥或令牌。
- 1.1.2 (4)：RSA 私钥改用 rsa-sha2-256/512 登录（`RsaSha2.swift`，Citadel 自带的只有 SHA-1）；支持 OpenSSH 格式的 ECDSA 私钥；连接失败时把每次尝试的完整原因写进终端屏幕；一键工具登录成功后命令失败，不再换认证方式重跑。
