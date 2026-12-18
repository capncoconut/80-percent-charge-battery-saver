import Darwin
import EightyPercentCore
import EightyPercentSystem
import Foundation
import OSLog
import Security

private final class ClientValidator: Sendable {
    private let logger = Logger(subsystem: HelperConstants.machServiceName, category: "security")
    private let helperTeamID: String?

    init() {
        self.helperTeamID = Self.currentProcessTeamID()
    }

    func validate(connection: NSXPCConnection) -> Bool {
        let pid = connection.processIdentifier
        guard pid > 0 else {
            logger.error("Rejected XPC connection with invalid PID.")
            return false
        }

        var guestCode: SecCode?
        let attrs = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
        let copyStatus = SecCodeCopyGuestWithAttributes(nil, attrs, SecCSFlags(), &guestCode)
        guard copyStatus == errSecSuccess, let code = guestCode else {
            logger.error("Rejected PID \(pid): SecCodeCopyGuestWithAttributes failed (\(copyStatus)).")
            return false
        }

        var staticCode: SecStaticCode?
        let staticStatus = SecCodeCopyStaticCode(code, SecCSFlags(), &staticCode)
        guard staticStatus == errSecSuccess, let sCode = staticCode else {
            logger.error("Rejected PID \(pid): SecCodeCopyStaticCode failed (\(staticStatus)).")
            return false
        }

        var infoCF: CFDictionary?
        let infoStatus = SecCodeCopySigningInformation(
            sCode,
            SecCSFlags(rawValue: kSecCSSigningInformation),
            &infoCF
        )
        guard infoStatus == errSecSuccess, let info = infoCF as? [String: Any] else {
            logger.error("Rejected PID \(pid): unable to inspect signing info (\(infoStatus)).")
            return false
        }

        let identifier = info[kSecCodeInfoIdentifier as String] as? String ?? ""
        let clientTeamID = info[kSecCodeInfoTeamIdentifier as String] as? String

        let allowedIdentifiers: Set<String> = [
            HelperConstants.appBundleID,
            "EightyPercentApp"
        ]
        guard allowedIdentifiers.contains(identifier) else {
            logger.error("Rejected PID \(pid): unexpected identifier '\(identifier)'.")
            return false
        }

        // If the helper itself is signed with a Developer/Team ID, require an exact Team ID match.
        if let expectedTeam = helperTeamID, !expectedTeam.isEmpty {
            guard clientTeamID == expectedTeam else {
                logger.error("Rejected PID \(pid): Team ID mismatch.")
                return false
            }
            let validStatus = SecCodeCheckValidity(code, SecCSFlags(), nil)
            guard validStatus == errSecSuccess else {
                logger.error("Rejected PID \(pid): code signature invalid (\(validStatus)).")
                return false
            }
        }

        return true
    }

    private static func currentProcessTeamID() -> String? {
        var selfCode: SecCode?
        guard SecCodeCopySelf(SecCSFlags(), &selfCode) == errSecSuccess, let code = selfCode else {
            return nil
        }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, SecCSFlags(), &staticCode) == errSecSuccess, let sCode = staticCode else {
            return nil
        }
        var infoCF: CFDictionary?
        guard SecCodeCopySigningInformation(sCode, SecCSFlags(rawValue: kSecCSSigningInformation), &infoCF) == errSecSuccess,
              let info = infoCF as? [String: Any]
        else {
            return nil
        }
        return info[kSecCodeInfoTeamIdentifier as String] as? String
    }
}

private final class HelperServiceDelegate: NSObject, NSXPCListenerDelegate, EightyPercentHelperProtocol, @unchecked Sendable {
    private let logger = Logger(subsystem: HelperConstants.machServiceName, category: "service")
    private let workQueue = DispatchQueue(label: "com.eightypercent.helper.work")
    private let validator = ClientValidator()
    private let chargeBackend = AutoDetectChargeBackend()
    private let lowPowerController = LowPowerModeController()

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        guard validator.validate(connection: newConnection) else {
            return false
        }

        newConnection.exportedInterface = NSXPCInterface(with: EightyPercentHelperProtocol.self)
        newConnection.exportedObject = self
        newConnection.invalidationHandler = { [logger] in
            logger.debug("XPC client connection invalidated.")
        }
        newConnection.interruptionHandler = { [logger] in
            logger.debug("XPC client connection interrupted.")
        }
        newConnection.resume()
        logger.info("Accepted XPC connection from PID \(newConnection.processIdentifier).")
        return true
    }

    func setChargeLimit(
        enabled: Bool,
        limitPercent: Int,
        withReply reply: @escaping @Sendable (Bool, String?) -> Void
    ) {
        workQueue.async { [chargeBackend, logger] in
            do {
                try chargeBackend.setChargeLimit(enabled: enabled, limitPercent: limitPercent)
                logger.info("Applied charge limit: enabled=\(enabled), limit=\(limitPercent)% via \(chargeBackend.backendName).")
                reply(true, nil)
            } catch {
                logger.error("Failed to apply charge limit: \(error.localizedDescription)")
                reply(false, error.localizedDescription)
            }
        }
    }

    func setLowPowerMode(
        enabled: Bool,
        withReply reply: @escaping @Sendable (Bool, String?) -> Void
    ) {
        workQueue.async { [lowPowerController, logger] in
            do {
                try lowPowerController.setEnabled(enabled)
                logger.info("Set Low Power Mode: enabled=\(enabled).")
                reply(true, nil)
            } catch {
                logger.error("Failed to set Low Power Mode: \(error.localizedDescription)")
                reply(false, error.localizedDescription)
            }
        }
    }

    func getDiagnostics(
        withReply reply: @escaping @Sendable (Data?, String?) -> Void
    ) {
        workQueue.async { [chargeBackend, lowPowerController] in
            let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
            let diagnostics = HelperDiagnostics(
                helperVersion: HelperConstants.helperVersion,
                uid: geteuid(),
                activeBackend: chargeBackend.backendName,
                macOSVersion: osVersion,
                isLowPowerModeEnabled: lowPowerController.isEnabled,
                chargeLimitStatus: chargeBackend.readChargeLimitStatus()
            )
            do {
                let data = try JSONEncoder().encode(diagnostics)
                reply(data, nil)
            } catch {
                reply(nil, error.localizedDescription)
            }
        }
    }

    func ping(withReply reply: @escaping @Sendable (String) -> Void) {
        reply(HelperConstants.helperVersion)
    }
}

private let logger = Logger(subsystem: HelperConstants.machServiceName, category: "main")
logger.info("Starting 80Percent helper daemon v\(HelperConstants.helperVersion) (euid=\(geteuid())).")

private let delegate = HelperServiceDelegate()
private let listener = NSXPCListener(machServiceName: HelperConstants.machServiceName)
listener.delegate = delegate
listener.resume()

RunLoop.main.run()
