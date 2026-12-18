import Darwin
import Foundation

public enum LowPowerModeError: LocalizedError, Sendable {
    case requiresRootPrivileges
    case pmsetFailed(exitCode: Int32, stderr: String)

    public var errorDescription: String? {
        switch self {
        case .requiresRootPrivileges:
            return "Toggling Low Power Mode requires the privileged helper running as root (UID 0)."
        case .pmsetFailed(let code, let stderr):
            let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty
                ? "pmset exited with status \(code)."
                : "pmset exited with status \(code): \(detail)"
        }
    }
}

public struct LowPowerModeController: Sendable {
    public init() {}

    public var isEnabled: Bool {
        ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    public func setEnabled(_ enabled: Bool) throws {
        guard geteuid() == 0 else {
            throw LowPowerModeError.requiresRootPrivileges
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-a", "lowpowermode", enabled ? "1" : "0"]

        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        process.standardOutput = Pipe()

        try process.run()
        process.waitUntilExit()

        if process.terminationStatus != 0 {
            let data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            let message = String(data: data, encoding: .utf8) ?? ""
            throw LowPowerModeError.pmsetFailed(exitCode: process.terminationStatus, stderr: message)
        }
    }
}
