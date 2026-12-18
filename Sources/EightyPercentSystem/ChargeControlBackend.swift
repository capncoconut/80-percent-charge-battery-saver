import CoreFoundation
import Darwin
import EightyPercentCore
import Foundation
import IOKit
import notify

public enum ChargeControlError: LocalizedError, Sendable {
    case requiresRootPrivileges
    case preferenceSyncFailed
    case smcConnectionFailed(kern_return_t)
    case smcKeyWriteDenied(key: String, status: kern_return_t)
    case unsupportedHardware(String)

    public var errorDescription: String? {
        switch self {
        case .requiresRootPrivileges:
            return "Charge limit control requires the privileged helper running as root (UID 0)."
        case .preferenceSyncFailed:
            return "Failed to synchronize PowerUIAgent charge-limit preferences."
        case .smcConnectionFailed(let kr):
            return "Failed to connect to AppleSMC (IOKit error 0x\(String(kr, radix: 16)))."
        case .smcKeyWriteDenied(let key, let status):
            return "SMC key \(key) write denied (status 0x\(String(status, radix: 16))). Modern macOS restricts raw SMC writes."
        case .unsupportedHardware(let message):
            return "Unsupported hardware or macOS configuration: \(message)"
        }
    }
}

public protocol ChargeControlBackend: Sendable {
    var backendName: String { get }
    func setChargeLimit(enabled: Bool, limitPercent: Int) throws
    func readChargeLimitStatus() -> ChargeLimitStatus
}

// MARK: - macOS 26+ Apple Silicon PowerUIAgent Backend

public final class PowerUIAgentBackend: ChargeControlBackend, Sendable {
    public let backendName = "PowerUIAgent (macOS 26+)"

    private static let domain = "com.apple.smartcharging.topoffprotection"
    private static let featureStateKey = "MCLFeatureState"
    private static let limitValueKey = "mclLimitValue"
    private static let darwinNotification = "com.apple.smartcharging.defaultschanged"

    public init() {}

    public func setChargeLimit(enabled: Bool, limitPercent: Int) throws {
        guard geteuid() == 0 else {
            throw ChargeControlError.requiresRootPrivileges
        }

        let clampedLimit = enabled ? min(max(limitPercent, 50), 100) : 100
        let featureState = enabled ? 1 : 0
        let domainCF = Self.domain as CFString

        CFPreferencesSetValue(
            Self.featureStateKey as CFString,
            NSNumber(value: featureState),
            domainCF,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        CFPreferencesSetValue(
            Self.limitValueKey as CFString,
            NSNumber(value: clampedLimit),
            domainCF,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )

        guard CFPreferencesSynchronize(domainCF, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else {
            throw ChargeControlError.preferenceSyncFailed
        }

        notify_post(Self.darwinNotification)
    }

    public func readChargeLimitStatus() -> ChargeLimitStatus {
        let domainCF = Self.domain as CFString
        CFPreferencesAppSynchronize(domainCF)

        let rawState = CFPreferencesCopyValue(
            Self.featureStateKey as CFString,
            domainCF,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        ) as? NSNumber

        let rawLimit = CFPreferencesCopyValue(
            Self.limitValueKey as CFString,
            domainCF,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        ) as? NSNumber

        let isActive = (rawState?.intValue ?? 0) == 1
        let effectiveLimit = isActive ? (rawLimit?.intValue ?? 80) : 100

        return ChargeLimitStatus(
            isLimitActive: isActive,
            effectiveLimitPercent: effectiveLimit,
            backendName: backendName,
            lastError: nil
        )
    }
}

// MARK: - Legacy AppleSMC Fallback Backend (macOS 14–25)

private struct SMCKeyDataVersion {
    var major: UInt8 = 0
    var minor: UInt8 = 0
    var build: UInt8 = 0
    var reserved: UInt8 = 0
    var release: UInt16 = 0
}

private struct SMCKeyDataPLimitData {
    var version: UInt16 = 0
    var length: UInt16 = 0
    var cpuPLimit: UInt32 = 0
    var gpuPLimit: UInt32 = 0
    var memPLimit: UInt32 = 0
}

private struct SMCKeyDataKeyInfo {
    var dataSize: UInt32 = 0
    var dataType: UInt32 = 0
    var dataAttributes: UInt8 = 0
}

private typealias SMCBytes = (
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
)

private struct SMCKeyData {
    var key: UInt32 = 0
    var vers = SMCKeyDataVersion()
    var pLimitData = SMCKeyDataPLimitData()
    var keyInfo = SMCKeyDataKeyInfo()
    var result: UInt8 = 0
    var status: UInt8 = 0
    var data8: UInt8 = 0
    var data32: UInt32 = 0
    var bytes: SMCBytes = (
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    )
}

public final class SMCChargeBackend: ChargeControlBackend, @unchecked Sendable {
    public let backendName = "AppleSMC (Legacy Fallback)"

    private let lock = NSLock()
    private var lastEnabled = false
    private var lastLimit = 100
    private var lastError: String?

    public init() {}

    public func setChargeLimit(enabled: Bool, limitPercent: Int) throws {
        guard geteuid() == 0 else {
            throw ChargeControlError.requiresRootPrivileges
        }

        let connection = try openSMC()
        defer { IOServiceClose(connection) }

        let targetLimit = enabled ? min(max(limitPercent, 50), 100) : 100

        // Try Intel BCLM first (hardware percentage cap)
        if keyExists(connection: connection, key: "BCLM") {
            let status = writeKey(connection: connection, key: "BCLM", bytes: [UInt8(targetLimit)])
            if status == kIOReturnSuccess {
                updateState(enabled: enabled, limit: targetLimit, error: nil)
                return
            }
            let err = ChargeControlError.smcKeyWriteDenied(key: "BCLM", status: status)
            updateState(enabled: false, limit: 100, error: err.localizedDescription)
            throw err
        }

        // Apple Silicon legacy binary inhibit keys (CHTE / CH0B+CH0C)
        let currentPct = BatteryReader.readSnapshot()?.percentage ?? 0
        let shouldInhibit = enabled && currentPct >= targetLimit

        if keyExists(connection: connection, key: "CHTE") {
            let bytes: [UInt8] = shouldInhibit ? [0x01, 0x00, 0x00, 0x00] : [0x00, 0x00, 0x00, 0x00]
            let status = writeKey(connection: connection, key: "CHTE", bytes: bytes)
            if status == kIOReturnSuccess {
                updateState(enabled: enabled, limit: targetLimit, error: nil)
                return
            }
            let err = ChargeControlError.smcKeyWriteDenied(key: "CHTE", status: status)
            updateState(enabled: false, limit: 100, error: err.localizedDescription)
            throw err
        }

        if keyExists(connection: connection, key: "CH0B") {
            let value: UInt8 = shouldInhibit ? 0x02 : 0x00
            let statusB = writeKey(connection: connection, key: "CH0B", bytes: [value])
            let statusC = keyExists(connection: connection, key: "CH0C")
                ? writeKey(connection: connection, key: "CH0C", bytes: [value])
                : kIOReturnSuccess
            if statusB == kIOReturnSuccess && statusC == kIOReturnSuccess {
                updateState(enabled: enabled, limit: targetLimit, error: nil)
                return
            }
            let err = ChargeControlError.smcKeyWriteDenied(key: "CH0B", status: statusB != kIOReturnSuccess ? statusB : statusC)
            updateState(enabled: false, limit: 100, error: err.localizedDescription)
            throw err
        }

        let err = ChargeControlError.unsupportedHardware("No writable SMC charge-control key found.")
        updateState(enabled: false, limit: 100, error: err.localizedDescription)
        throw err
    }

    public func readChargeLimitStatus() -> ChargeLimitStatus {
        lock.lock()
        defer { lock.unlock() }
        return ChargeLimitStatus(
            isLimitActive: lastEnabled,
            effectiveLimitPercent: lastEnabled ? lastLimit : 100,
            backendName: backendName,
            lastError: lastError
        )
    }

    private func updateState(enabled: Bool, limit: Int, error: String?) {
        lock.lock()
        defer { lock.unlock() }
        lastEnabled = enabled
        lastLimit = limit
        lastError = error
    }

    private func openSMC() throws -> io_connect_t {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != IO_OBJECT_NULL else {
            throw ChargeControlError.smcConnectionFailed(kIOReturnNotFound)
        }
        defer { IOObjectRelease(service) }

        var connection: io_connect_t = 0
        let kr = IOServiceOpen(service, mach_task_self_, 0, &connection)
        guard kr == kIOReturnSuccess else {
            throw ChargeControlError.smcConnectionFailed(kr)
        }
        return connection
    }

    private func fourCharCode(_ key: String) -> UInt32 {
        var result: UInt32 = 0
        for byte in key.utf8.prefix(4) {
            result = (result << 8) | UInt32(byte)
        }
        return result
    }

    private func keyExists(connection: io_connect_t, key: String) -> Bool {
        var input = SMCKeyData()
        input.key = fourCharCode(key)
        input.data8 = 9 // kSMCGetKeyInfo
        var output = SMCKeyData()
        let kr = callSMC(connection: connection, input: &input, output: &output)
        return kr == kIOReturnSuccess && output.result == 0 && output.keyInfo.dataSize > 0
    }

    private func writeKey(connection: io_connect_t, key: String, bytes: [UInt8]) -> kern_return_t {
        var input = SMCKeyData()
        input.key = fourCharCode(key)
        input.data8 = 6 // kSMCWriteKey
        input.keyInfo.dataSize = UInt32(bytes.count)
        withUnsafeMutableBytes(of: &input.bytes) { raw in
            for (index, byte) in bytes.prefix(32).enumerated() {
                raw[index] = byte
            }
        }
        var output = SMCKeyData()
        let kr = callSMC(connection: connection, input: &input, output: &output)
        if kr != kIOReturnSuccess {
            return kr
        }
        if output.result != 0 {
            return kIOReturnNotPrivileged
        }
        return kIOReturnSuccess
    }

    private func callSMC(
        connection: io_connect_t,
        input: inout SMCKeyData,
        output: inout SMCKeyData
    ) -> kern_return_t {
        var outputSize = MemoryLayout<SMCKeyData>.stride
        return IOConnectCallStructMethod(
            connection,
            2, // kSMCHandleYPCEvent
            &input,
            MemoryLayout<SMCKeyData>.stride,
            &output,
            &outputSize
        )
    }
}

// MARK: - Auto-Detect Backend Selector

public final class AutoDetectChargeBackend: ChargeControlBackend, Sendable {
    private let active: any ChargeControlBackend

    public var backendName: String {
        active.backendName
    }

    public init(osVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) {
        if osVersion.majorVersion >= 26 {
            self.active = PowerUIAgentBackend()
        } else {
            self.active = SMCChargeBackend()
        }
    }

    public func setChargeLimit(enabled: Bool, limitPercent: Int) throws {
        try active.setChargeLimit(enabled: enabled, limitPercent: limitPercent)
    }

    public func readChargeLimitStatus() -> ChargeLimitStatus {
        active.readChargeLimitStatus()
    }
}
