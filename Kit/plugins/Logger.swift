import Foundation
import os

// Logging through the unified logging system (os.Logger): thread-safe, cheap when nobody is
// listening, and visible in Console.app or with
//   log stream --predicate 'subsystem == "net.breatheoften.macstats"'
nonisolated public struct NextLog: Sendable {
    public static let shared = NextLog()

    private static let subsystem = Bundle.main.bundleIdentifier ?? "net.breatheoften.macstats"

    private let logger: Logger

    public init(category: String = "App") {
        self.logger = Logger(subsystem: NextLog.subsystem, category: category)
    }

    public func copy(category: String? = nil) -> NextLog {
        NextLog(category: category ?? "App")
    }

    fileprivate func debug(_ message: String, _ file: String, _ line: UInt) {
        self.logger.debug("\(NextLog.location(file, line), privacy: .public) \(message, privacy: .public)")
    }

    fileprivate func info(_ message: String, _ file: String, _ line: UInt) {
        self.logger.info("\(NextLog.location(file, line), privacy: .public) \(message, privacy: .public)")
    }

    fileprivate func error(_ message: String, _ file: String, _ line: UInt) {
        self.logger.error("\(NextLog.location(file, line), privacy: .public) \(message, privacy: .public)")
    }

    private static func location(_ file: String, _ line: UInt) -> String {
        "\(file.split(separator: "/").last.map(String.init) ?? file):\(line)"
    }
}

public nonisolated func debug(_ message: String, log: NextLog = NextLog.shared, file: String = #file, line: UInt = #line) {
    log.debug(message, file, line)
}

public nonisolated func info(_ message: String, log: NextLog = NextLog.shared, file: String = #file, line: UInt = #line) {
    log.info(message, file, line)
}

public nonisolated func error(_ message: String, log: NextLog = NextLog.shared, file: String = #file, line: UInt = #line) {
    log.error(message, file, line)
}

public nonisolated func error_msg(_ message: String, log: NextLog = NextLog.shared, file: String = #file, line: UInt = #line) {
    log.error(message, file, line)
}
