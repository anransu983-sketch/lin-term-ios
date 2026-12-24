import Foundation
import os

/// 琳终端的最小日志（拆分前终端代码调用 LinLog，独立 App 里
/// 只写系统日志，不带琳的日志落盘/诊断页那套）。
final class LinLog {
    static let shared = LinLog()
    private let logger = Logger(subsystem: "com.suanran.linterm", category: "ssh")
    func add(_ tag: String, _ message: String) {
        logger.info("[\(tag, privacy: .public)] \(message, privacy: .public)")
    }
}
