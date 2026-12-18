import Foundation

public enum TopUpState: Equatable, Sendable {
    case inactive
    case active(sawACPower: Bool)

    public var isActive: Bool {
        if case .active = self { return true }
        return false
    }
}

public enum TopUpCompletionReason: Equatable, Sendable {
    case reachedFullCharge
    case unplugged
    case cancelled
    case protectionDisabled
}

public struct ChargeCommand: Equatable, Sendable {
    public let enabled: Bool
    public let limitPercent: Int

    public init(enabled: Bool, limitPercent: Int) {
        self.enabled = enabled
        self.limitPercent = limitPercent
    }
}

public enum PolicyAction: Equatable, Sendable {
    case applyChargeLimit(enabled: Bool, limitPercent: Int)
    case setLowPowerMode(enabled: Bool)
    case topUpCompleted(reason: TopUpCompletionReason)
}

public struct BatteryPolicyEngine: Sendable {
    public private(set) var topUpState: TopUpState = .inactive
    public private(set) var appManagedLowPowerMode: Bool = false
    public private(set) var userSuppressedLowPowerUntilRecovery: Bool = false

    private var confirmedLowPowerModeOn: Bool = false
    private var lastAppliedChargeCommand: ChargeCommand?

    public init() {}

    public mutating func startTopUp(currentSnapshot: BatterySnapshot?) {
        let onAC = currentSnapshot?.isPluggedIn ?? false
        topUpState = .active(sawACPower: onAC)
    }

    public mutating func cancelTopUp() -> PolicyAction? {
        guard topUpState.isActive else { return nil }
        topUpState = .inactive
        return .topUpCompleted(reason: .cancelled)
    }

    public mutating func clearAppliedChargeCommand() {
        lastAppliedChargeCommand = nil
    }

    public mutating func revertLowPowerActivationOnFailure() {
        appManagedLowPowerMode = false
        confirmedLowPowerModeOn = false
    }

    public mutating func reconcileAfterWake(
        snapshot: BatterySnapshot,
        config: ProtectionConfig
    ) -> [PolicyAction] {
        lastAppliedChargeCommand = nil
        return evaluate(snapshot: snapshot, config: config)
    }

    public mutating func evaluate(
        snapshot: BatterySnapshot,
        config: ProtectionConfig
    ) -> [PolicyAction] {
        var actions: [PolicyAction] = []

        // 1. Evaluate Top-Up lifecycle
        if !config.isProtectionEnabled {
            if topUpState.isActive {
                topUpState = .inactive
                actions.append(.topUpCompleted(reason: .protectionDisabled))
            }
        } else if case .active(let sawACPower) = topUpState {
            let nowSawAC = sawACPower || snapshot.isPluggedIn
            if snapshot.isCharged || snapshot.percentage >= 99 {
                topUpState = .inactive
                actions.append(.topUpCompleted(reason: .reachedFullCharge))
            } else if nowSawAC && !snapshot.isPluggedIn {
                topUpState = .inactive
                actions.append(.topUpCompleted(reason: .unplugged))
            } else {
                topUpState = .active(sawACPower: nowSawAC)
            }
        }

        // 2. Evaluate Charge Limit
        let desiredCharge: ChargeCommand
        if config.isProtectionEnabled && !topUpState.isActive {
            desiredCharge = ChargeCommand(enabled: true, limitPercent: config.chargeLimitPercent)
        } else {
            desiredCharge = ChargeCommand(enabled: false, limitPercent: 100)
        }

        if desiredCharge != lastAppliedChargeCommand {
            lastAppliedChargeCommand = desiredCharge
            actions.append(
                .applyChargeLimit(
                    enabled: desiredCharge.enabled,
                    limitPercent: desiredCharge.limitPercent
                )
            )
        }

        // 3. Evaluate Low Power Mode
        if !config.isProtectionEnabled || !config.isAutoLowPowerEnabled {
            if appManagedLowPowerMode {
                if snapshot.isLowPowerModeEnabled || !confirmedLowPowerModeOn {
                    actions.append(.setLowPowerMode(enabled: false))
                }
                appManagedLowPowerMode = false
                confirmedLowPowerModeOn = false
            }
            userSuppressedLowPowerUntilRecovery = false
            return actions
        }

        // Observe confirmation when LPM transitions to ON
        if appManagedLowPowerMode && snapshot.isLowPowerModeEnabled {
            confirmedLowPowerModeOn = true
        }

        // Auto-recovery condition: plugged into AC OR battery recovered to threshold + hysteresis
        let recovered = snapshot.isPluggedIn || snapshot.percentage >= config.lowPowerRecoveryPercent
        if recovered {
            userSuppressedLowPowerUntilRecovery = false
            if appManagedLowPowerMode {
                if snapshot.isLowPowerModeEnabled || !confirmedLowPowerModeOn {
                    actions.append(.setLowPowerMode(enabled: false))
                }
                appManagedLowPowerMode = false
                confirmedLowPowerModeOn = false
            }
            return actions
        }

        // Not recovered (on battery and below recovery threshold)
        // Detect if the user manually turned LPM OFF after we activated it
        if appManagedLowPowerMode && confirmedLowPowerModeOn && !snapshot.isLowPowerModeEnabled {
            appManagedLowPowerMode = false
            confirmedLowPowerModeOn = false
            userSuppressedLowPowerUntilRecovery = true
            return actions
        }

        // Trigger ON at or below threshold on battery
        if !snapshot.isPluggedIn
            && snapshot.percentage <= config.lowPowerThresholdPercent
            && !snapshot.isLowPowerModeEnabled
            && !appManagedLowPowerMode
            && !userSuppressedLowPowerUntilRecovery
        {
            appManagedLowPowerMode = true
            confirmedLowPowerModeOn = false
            actions.append(.setLowPowerMode(enabled: true))
        }

        return actions
    }
}
