import AppKit
import EightyPercentCore
import EightyPercentSystem
import Foundation
import Observation
import ServiceManagement

public enum HelperConnectionState: Equatable {
    case checking
    case connected
    case requiresApproval
    case notInstalled
    case error(String)

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

@MainActor
@Observable
public final class AppController {
    private static let configDefaultsKey = "com.eightypercent.protectionConfig"

    public var config: ProtectionConfig {
        didSet {
            guard config != oldValue else { return }
            saveConfig()
            scheduleConfigEvaluation()
        }
    }

    public private(set) var snapshot: BatterySnapshot?
    public private(set) var helperState: HelperConnectionState = .checking
    public private(set) var diagnostics: HelperDiagnostics?
    public private(set) var lastActionError: String?
    public private(set) var statusBannerMessage: String?
    public private(set) var isTopUpActive: Bool = false
    public private(set) var isAppManagingLowPower: Bool = false
    public private(set) var launchAtLogin: Bool = false

    private let monitor = BatteryMonitor()
    private let xpcClient = HelperXPCClient()
    private let daemonService = SMAppService.daemon(plistName: HelperConstants.plistName)
    private var policyEngine = BatteryPolicyEngine()
    private var debounceTask: Task<Void, Never>?

    public init() {
        self.config = Self.loadConfig()
        self.launchAtLogin = (SMAppService.mainApp.status == .enabled)

        monitor.onSnapshot = { [weak self] newSnapshot in
            self?.handleSnapshot(newSnapshot)
        }
        monitor.onWake = { [weak self] in
            self?.handleWake()
        }
        monitor.start()

        Task {
            await refreshHelperConnection()
        }
    }

    // MARK: - Computed UI Properties

    public var menuBarTitle: String {
        guard let pct = snapshot?.percentage else { return "--%" }
        return "\(pct)%"
    }

    public var menuBarSymbolName: String {
        guard let snapshot else { return "battery.50" }
        if snapshot.isLowPowerModeEnabled {
            return "battery.25percent"
        }
        if isTopUpActive && snapshot.isPluggedIn {
            return "battery.100percent.bolt"
        }
        if config.isProtectionEnabled && snapshot.isPluggedIn && !snapshot.isCharging {
            return "shield.checkered"
        }
        if snapshot.isCharging {
            return "battery.100percent.bolt"
        }
        switch snapshot.percentage {
        case 88...100: return "battery.100percent"
        case 63..<88: return "battery.75percent"
        case 38..<63: return "battery.50percent"
        case 13..<38: return "battery.25percent"
        default: return "battery.0percent"
        }
    }

    public var statusSubtitle: String {
        guard let snapshot else { return "Reading battery…" }

        if isTopUpActive {
            return snapshot.isPluggedIn
                ? "Topping up to 100% once"
                : "Top-up armed (plug in to charge to 100%)"
        }

        if snapshot.isLowPowerModeEnabled {
            if isAppManagingLowPower {
                return "Low Power Mode active (auto at ≤\(config.lowPowerThresholdPercent)%)"
            }
            return "Low Power Mode active"
        }

        if config.isProtectionEnabled {
            if snapshot.isPluggedIn {
                if !snapshot.isCharging && snapshot.percentage >= config.chargeLimitPercent - 1 {
                    return "Holding at \(config.chargeLimitPercent)% • AC Power"
                }
                return "Charging to \(config.chargeLimitPercent)% limit"
            }
            if let mins = snapshot.timeRemainingMinutes {
                return "On Battery • \(Self.formatMinutes(mins)) left"
            }
            return "On Battery • Protected"
        }

        if snapshot.isCharging {
            return "Charging (Protection Off)"
        }
        return snapshot.isPluggedIn ? "On AC Power (Protection Off)" : "On Battery (Protection Off)"
    }

    // MARK: - User Actions

    public func toggleTopUp() {
        if policyEngine.topUpState.isActive {
            if let action = policyEngine.cancelTopUp() {
                syncPolicyFlags()
                Task { await execute([action]) }
            }
            evaluateCurrentSnapshot()
        } else {
            policyEngine.startTopUp(currentSnapshot: snapshot)
            syncPolicyFlags()
            evaluateCurrentSnapshot()
        }
    }

    public func installHelperDaemon() {
        lastActionError = nil
        do {
            try daemonService.register()
            if daemonService.status == .requiresApproval {
                helperState = .requiresApproval
                SMAppService.openSystemSettingsLoginItems()
            } else {
                Task { await refreshHelperConnection() }
            }
        } catch {
            // If SMAppService reports an error (e.g., running outside a signed .app bundle),
            // surface a helpful diagnostic message and still probe XPC.
            helperState = .error(error.localizedDescription)
            Task { await refreshHelperConnection() }
        }
    }

    public func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    public func refreshHelperConnection() async {
        helperState = .checking
        do {
            _ = try await xpcClient.ping()
            let diag = try await xpcClient.getDiagnostics()
            diagnostics = diag
            helperState = .connected
            lastActionError = nil
            policyEngine.clearAppliedChargeCommand()
            evaluateCurrentSnapshot()
        } catch {
            diagnostics = nil
            switch daemonService.status {
            case .requiresApproval:
                helperState = .requiresApproval
            case .notRegistered:
                helperState = .notInstalled
            case .enabled:
                helperState = .error(error.localizedDescription)
            case .notFound:
                helperState = .notInstalled
            @unknown default:
                helperState = .error(error.localizedDescription)
            }
        }
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        } catch {
            lastActionError = "Launch at Login update failed: \(error.localizedDescription)"
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        }
    }

    public func quitApp() {
        NSApplication.shared.terminate(nil)
    }

    // MARK: - Internal Pipeline

    private func handleSnapshot(_ newSnapshot: BatterySnapshot) {
        snapshot = newSnapshot
        evaluateCurrentSnapshot()
    }

    private func handleWake() {
        guard let snapshot else { return }
        let actions = policyEngine.reconcileAfterWake(snapshot: snapshot, config: config)
        syncPolicyFlags()
        Task { await execute(actions) }
    }

    private func scheduleConfigEvaluation() {
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.evaluateCurrentSnapshot()
        }
    }

    private func evaluateCurrentSnapshot() {
        guard let snapshot else { return }
        let actions = policyEngine.evaluate(snapshot: snapshot, config: config)
        syncPolicyFlags()
        guard !actions.isEmpty else { return }
        Task { await execute(actions) }
    }

    private func syncPolicyFlags() {
        isTopUpActive = policyEngine.topUpState.isActive
        isAppManagingLowPower = policyEngine.appManagedLowPowerMode
    }

    private func execute(_ actions: [PolicyAction]) async {
        for action in actions {
            switch action {
            case .applyChargeLimit(let enabled, let limitPercent):
                guard helperState.isConnected else {
                    policyEngine.clearAppliedChargeCommand()
                    continue
                }
                do {
                    try await xpcClient.setChargeLimit(enabled: enabled, limitPercent: limitPercent)
                    lastActionError = nil
                    diagnostics = try? await xpcClient.getDiagnostics()
                } catch {
                    policyEngine.clearAppliedChargeCommand()
                    lastActionError = error.localizedDescription
                }

            case .setLowPowerMode(let enabled):
                guard helperState.isConnected else {
                    if enabled {
                        policyEngine.revertLowPowerActivationOnFailure()
                        syncPolicyFlags()
                    }
                    continue
                }
                do {
                    try await xpcClient.setLowPowerMode(enabled: enabled)
                    lastActionError = nil
                    diagnostics = try? await xpcClient.getDiagnostics()
                } catch {
                    if enabled {
                        policyEngine.revertLowPowerActivationOnFailure()
                        syncPolicyFlags()
                    }
                    lastActionError = error.localizedDescription
                }

            case .topUpCompleted(let reason):
                switch reason {
                case .reachedFullCharge:
                    statusBannerMessage = "Top-up reached 100%. Restored \(config.chargeLimitPercent)% limit."
                case .unplugged:
                    statusBannerMessage = "Charger unplugged. Restored \(config.chargeLimitPercent)% limit."
                case .cancelled:
                    statusBannerMessage = "Top-up cancelled. Restored \(config.chargeLimitPercent)% limit."
                case .protectionDisabled:
                    statusBannerMessage = nil
                }
            }
        }
    }

    // MARK: - Persistence & Formatting

    private func saveConfig() {
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: Self.configDefaultsKey)
        }
    }

    private static func loadConfig() -> ProtectionConfig {
        guard let data = UserDefaults.standard.data(forKey: configDefaultsKey),
              let decoded = try? JSONDecoder().decode(ProtectionConfig.self, from: data)
        else {
            return ProtectionConfig()
        }
        return decoded
    }

    private static func formatMinutes(_ minutes: Int) -> String {
        let hours = minutes / 60
        let mins = minutes % 60
        if hours > 0 {
            return "\(hours)h \(mins)m"
        }
        return "\(mins)m"
    }
}
