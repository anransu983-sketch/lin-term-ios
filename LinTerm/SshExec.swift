import Foundation

// MARK: - exec 通道（指纹校验在认证前，与终端同一套 TOFU）
enum SshExec {
    /// confirm(fp, isMismatch) 在主线程弹确认；返回是否信任。
    static func run(host: SshHost, command: String, timeoutSec: Int,
                    confirm: @escaping @MainActor (String, Bool) async -> Bool) async throws -> String {
        let login = try await SshAuth.login(host: host)
        let verifier = SshHostKeyVerifier(host: host, confirm: confirm)
        let cancelToken = CancelToken()
        return try await withTaskCancellationHandler {
            do {
                let connection = try await sshConnect(
                    request: login, verifier: verifier, cancel: cancelToken)
                do {
                    let output = try await connection.exec(
                        command: command, timeoutSecs: UInt32(clamping: timeoutSec),
                        cancel: cancelToken)
                    await connection.close()
                    return output
                } catch {
                    await connection.close()
                    throw error
                }
            } catch CoreError.Cancelled {
                throw CancellationError()
            } catch {
                throw SshCoreText.displayable(error)
            }
        } onCancel: {
            cancelToken.cancel()
        }
    }
}
