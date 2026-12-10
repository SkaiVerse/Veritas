import Foundation
import OSLog
import Darwin

private nonisolated(unsafe) var veritasCrashPathCStr: UnsafeMutablePointer<CChar>?
private nonisolated(unsafe) var veritasAltStackBuffer: UnsafeMutableRawPointer?

private func veritasSignalHandler(_ sig: Int32) {
    if let path = veritasCrashPathCStr {
        let fd = Darwin.open(path, O_WRONLY | O_CREAT | O_APPEND, S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH)
        if fd >= 0 {
            let banner: StaticString = "\n[FATAL SIGNAL] Process received termination signal ("
            _ = banner.withUTF8Buffer { buf in
                Darwin.write(fd, buf.baseAddress, buf.count)
            }
            // Write ASCII digits of signal number async-signal-safely
            var num = sig < 0 ? -sig : sig
            var digits: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 0]
            var idx = digits.count
            if num == 0 {
                idx -= 1
                digits[idx] = 48
            } else {
                while num > 0 && idx > 0 {
                    idx -= 1
                    digits[idx] = UInt8(48 + (num % 10))
                    num /= 10
                }
            }
            digits.withUnsafeBufferPointer { ptr in
                if let base = ptr.baseAddress {
                    _ = Darwin.write(fd, base + idx, digits.count - idx)
                }
            }
            let suffix: StaticString = ")\nCheck iPad Settings > Privacy & Security > Analytics & Improvements for full IPS trace if needed.\n"
            _ = suffix.withUTF8Buffer { buf in
                Darwin.write(fd, buf.baseAddress, buf.count)
            }
            Darwin.close(fd)
        }
    }
    Darwin.signal(sig, SIG_DFL)
    Darwin.raise(sig)
}

/// Offline, thread-safe application & crash diagnostics logger for Veritas.
/// Writes bounded persistent logs directly inside the iPadOS Files-visible app folder:
/// `Documents/Logs/Veritas-AppLog.txt` (`On My iPad -> Veritas -> Logs -> Veritas-AppLog.txt`)
/// so users can share it like any document even if the app crashes at startup.
public final class AppLogManager: @unchecked Sendable {
    public enum Level: String, Sendable {
        case info = "INFO"
        case warning = "WARN"
        case error = "ERROR"
        case crash = "CRASH"
    }

    public static let shared = AppLogManager()
    public static let buildCommitTag = "os-commit-C"

    private let osLogger = Logger(subsystem: "com.veritas.notes", category: "VeritasApp")
    private let queue = DispatchQueue(label: "com.veritas.applog.serial")
    private let isoFormatter: ISO8601DateFormatter

    private let logsDirectory: URL
    public let logFileURL: URL
    public let crashFileURL: URL
    public let crashHistoryURL: URL

    private var handlersInstalled = false
    public private(set) var hasPreviousCrashReport = false
    public private(set) var previousCrashSummary: String?

    private let maxLogBytes = 1_500_000

    private init() {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        self.isoFormatter = fmt

        // Saved inside iPadOS Files-visible app Documents/Logs folder (`UIFileSharingEnabled = true`)
        let docsDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        self.logsDirectory = docsDir.appendingPathComponent("Logs", isDirectory: true)
        self.logFileURL = logsDirectory.appendingPathComponent("Veritas-AppLog.txt")
        self.crashFileURL = logsDirectory.appendingPathComponent("Veritas-Crash-Last.txt")
        self.crashHistoryURL = logsDirectory.appendingPathComponent("Veritas-Crash-History.txt")

        try? FileManager.default.createDirectory(at: logsDirectory, withIntermediateDirectories: true)
        rotateIfOversized()
        ingestPreviousCrashIfAny()
    }

    /// Installs Objective-C exception & POSIX signal crash hooks and records startup environment info.
    public func installCrashHandlersAndLogLaunch() {
        queue.sync {
            guard !handlersInstalled else { return }
            handlersInstalled = true

            if veritasCrashPathCStr == nil {
                veritasCrashPathCStr = strdup(crashFileURL.path)
            }

            NSSetUncaughtExceptionHandler { exception in
                let reason = exception.reason ?? "Unknown reason"
                let stack = exception.callStackSymbols.joined(separator: "\n")
                let text = """
                [UNCAUGHT EXCEPTION] \(Date())
                Name: \(exception.name.rawValue)
                Reason: \(reason)
                Stack Trace:
                \(stack)

                """
                if let cstr = veritasCrashPathCStr {
                    let path = String(cString: cstr)
                    let url = URL(fileURLWithPath: path)
                    if let data = text.data(using: .utf8) {
                        try? data.write(to: url, options: .atomic)
                    }
                }
            }

            if veritasAltStackBuffer == nil {
                let stackSize = max(Int(SIGSTKSZ), 65_536)
                let mem = UnsafeMutableRawPointer.allocate(byteCount: stackSize, alignment: 16)
                veritasAltStackBuffer = mem
                var ss = stack_t(ss_sp: mem, ss_size: stackSize, ss_flags: 0)
                _ = Darwin.sigaltstack(&ss, nil)
            }

            typealias CSigactionFn = @convention(c) (Int32, UnsafePointer<sigaction>?, UnsafeMutablePointer<sigaction>?) -> Int32
            let sigactionSym = Darwin.dlsym(UnsafeMutableRawPointer(bitPattern: -2), "sigaction")
            let sigactionFn: CSigactionFn? = sigactionSym.map { unsafeBitCast($0, to: CSigactionFn.self) }

            let actPtr = UnsafeMutablePointer<sigaction>.allocate(capacity: 1)
            defer { actPtr.deallocate() }
            memset(actPtr, 0, MemoryLayout<sigaction>.stride)
            actPtr.pointee.__sigaction_u.__sa_handler = veritasSignalHandler
            actPtr.pointee.sa_flags = SA_ONSTACK | SA_RESETHAND

            for sig in [SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGTRAP] {
                if let sigactionFn, sigactionFn(sig, actPtr, nil) == 0 {
                    continue
                }
                Darwin.signal(sig, veritasSignalHandler)
            }
        }

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let buildNum = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        let machine = hardwareModelIdentifier()
        log(.info, category: "APP", "Launch Veritas \(version) (\(buildNum)) on \(machine), OS: \(osVersion)")
    }

    public func log(_ level: Level = .info, category: String, _ message: String) {
        let timestamp = isoFormatter.string(from: Date())
        let line = "[\(timestamp)] [\(level.rawValue)] [\(category)] \(message)\n"

        switch level {
        case .info:
            osLogger.info("[\(category, privacy: .public)] \(message, privacy: .public)")
        case .warning:
            osLogger.warning("[\(category, privacy: .public)] \(message, privacy: .public)")
        case .error, .crash:
            osLogger.error("[\(category, privacy: .public)] \(message, privacy: .public)")
        }

        queue.async { [weak self] in
            guard let self, let data = line.data(using: .utf8) else { return }
            self.appendDataToLog(data)
        }
    }

    public func logSync(_ level: Level = .info, category: String, _ message: String) {
        let timestamp = isoFormatter.string(from: Date())
        let line = "[\(timestamp)] [\(level.rawValue)] [\(category)] \(message)\n"

        switch level {
        case .info:
            osLogger.info("[\(category, privacy: .public)] \(message, privacy: .public)")
        case .warning:
            osLogger.warning("[\(category, privacy: .public)] \(message, privacy: .public)")
        case .error, .crash:
            osLogger.error("[\(category, privacy: .public)] \(message, privacy: .public)")
        }

        queue.sync {
            guard let data = line.data(using: .utf8) else { return }
            self.appendDataToLog(data)
        }
    }

    public func recentLogText(maxLines: Int = 220) -> String {
        queue.sync {
            let content = (try? String(contentsOf: logFileURL, encoding: .utf8)) ?? ""
            var lines = content.components(separatedBy: .newlines)
            if lines.count > maxLines {
                lines = Array(lines.suffix(maxLines))
            }
            let body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if body.isEmpty {
                return "No log entries recorded yet."
            }
            return body
        }
    }

    public func exportCombinedReportFile() -> URL? {
        queue.sync {
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
            let buildNum = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
            let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
            let machine = hardwareModelIdentifier()

            var parts: [String] = []
            parts.append("=== VERITAS DIAGNOSTICS REPORT ===")
            parts.append("Generated: \(isoFormatter.string(from: Date()))")
            parts.append("App Version: \(version) (\(buildNum))")
            parts.append("Device Model: \(machine)")
            parts.append("OS Version: \(osVersion)")
            parts.append("")

            if let crash = previousCrashSummary, !crash.isEmpty {
                parts.append("=== PREVIOUS SESSION CRASH REPORT ===")
                parts.append(crash)
                parts.append("")
            }

            if let activeCrash = try? String(contentsOf: crashFileURL, encoding: .utf8),
               !activeCrash.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                parts.append("=== RAW CRASH BUFFER ===")
                parts.append(activeCrash)
                parts.append("")
            }

            let sessionText = (try? String(contentsOf: logFileURL, encoding: .utf8)) ?? "(empty)"
            parts.append("=== APPLICATION LOG ===")
            parts.append(sessionText)

            let combined = parts.joined(separator: "\n")
            let exportURL = logsDirectory.appendingPathComponent("Veritas-Diagnostics-Report.txt")
            do {
                try combined.write(to: exportURL, atomically: true, encoding: .utf8)
                return exportURL
            } catch {
                return nil
            }
        }
    }

    public func clearLogs() {
        queue.sync {
            try? "".write(to: logFileURL, atomically: true, encoding: .utf8)
            try? FileManager.default.removeItem(at: crashFileURL)
            try? FileManager.default.removeItem(at: crashHistoryURL)
            hasPreviousCrashReport = false
            previousCrashSummary = nil
        }
        log(.info, category: "APP", "Logs cleared by user.")
    }

    // MARK: - Internal Storage

    private func ingestPreviousCrashIfAny() {
        guard FileManager.default.fileExists(atPath: crashFileURL.path),
              let raw = try? String(contentsOf: crashFileURL, encoding: .utf8),
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        hasPreviousCrashReport = true
        previousCrashSummary = raw

        let header = "\n[PREVIOUS CRASH RECOVERED AT STARTUP]\n\(raw)\n"
        if let data = header.data(using: .utf8) {
            appendDataToLog(data)
            if FileManager.default.fileExists(atPath: crashHistoryURL.path),
               let handle = try? FileHandle(forWritingTo: crashHistoryURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: crashHistoryURL, options: .atomic)
            }
        }
        try? FileManager.default.removeItem(at: crashFileURL)
    }

    private func appendDataToLog(_ data: Data) {
        if !FileManager.default.fileExists(atPath: logFileURL.path) {
            try? data.write(to: logFileURL, options: .atomic)
            return
        }
        if let handle = try? FileHandle(forWritingTo: logFileURL) {
            defer { try? handle.close() }
            do {
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } catch {
                // Ignore transient disk write failures
            }
        }
        rotateIfOversized()
    }

    private func rotateIfOversized() {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: logFileURL.path),
              let size = attrs[.size] as? Int,
              size > maxLogBytes,
              let data = try? Data(contentsOf: logFileURL) else {
            return
        }
        let keepCount = maxLogBytes / 2
        let tail = data.suffix(keepCount)
        try? tail.write(to: logFileURL, options: .atomic)
    }

    private func hardwareModelIdentifier() -> String {
        var systemInfo = utsname()
        uname(&systemInfo)
        return withUnsafePointer(to: &systemInfo.machine) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(_SYS_NAMELEN)) {
                String(cString: $0)
            }
        }
    }
}
