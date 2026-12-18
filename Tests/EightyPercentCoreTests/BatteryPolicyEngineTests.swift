import EightyPercentCore
import XCTest

final class BatteryPolicyEngineTests: XCTestCase {
    private func makeSnapshot(
        percentage: Int,
        isPluggedIn: Bool = false,
        isCharging: Bool = false,
        isCharged: Bool = false,
        isLowPowerModeEnabled: Bool = false
    ) -> BatterySnapshot {
        BatterySnapshot(
            percentage: percentage,
            isPluggedIn: isPluggedIn,
            isCharging: isCharging,
            isCharged: isCharged,
            isLowPowerModeEnabled: isLowPowerModeEnabled
        )
    }

    func testDefaultProtectionApplies80PercentOnceAndIsIdempotent() {
        var engine = BatteryPolicyEngine()
        let config = ProtectionConfig()
        let snap = makeSnapshot(percentage: 65, isPluggedIn: true, isCharging: true)

        let first = engine.evaluate(snapshot: snap, config: config)
        XCTAssertEqual(first, [.applyChargeLimit(enabled: true, limitPercent: 80)])

        let second = engine.evaluate(snapshot: snap, config: config)
        XCTAssertTrue(second.isEmpty, "Identical state should not re-emit commands")
    }

    func testUpdatingChargeLimitSliderEmitsNewLimit() {
        var engine = BatteryPolicyEngine()
        var config = ProtectionConfig(chargeLimitPercent: 80)
        let snap = makeSnapshot(percentage: 60, isPluggedIn: true, isCharging: true)

        _ = engine.evaluate(snapshot: snap, config: config)

        config.chargeLimitPercent = 70
        let actions = engine.evaluate(snapshot: snap, config: config)
        XCTAssertEqual(actions, [.applyChargeLimit(enabled: true, limitPercent: 70)])
    }

    func testDisablingProtectionRemovesLimitAndRestoresAppManagedLowPowerMode() {
        var engine = BatteryPolicyEngine()
        var config = ProtectionConfig()

        // Activate LPM at 19% on battery
        let lowSnap = makeSnapshot(percentage: 19, isPluggedIn: false, isLowPowerModeEnabled: false)
        let activateActions = engine.evaluate(snapshot: lowSnap, config: config)
        XCTAssertEqual(
            activateActions,
            [
                .applyChargeLimit(enabled: true, limitPercent: 80),
                .setLowPowerMode(enabled: true)
            ]
        )

        // Confirm LPM is now active
        let confirmedSnap = makeSnapshot(percentage: 19, isPluggedIn: false, isLowPowerModeEnabled: true)
        XCTAssertTrue(engine.evaluate(snapshot: confirmedSnap, config: config).isEmpty)

        // Disable protection
        config.isProtectionEnabled = false
        let disableActions = engine.evaluate(snapshot: confirmedSnap, config: config)
        XCTAssertEqual(
            disableActions,
            [
                .applyChargeLimit(enabled: false, limitPercent: 100),
                .setLowPowerMode(enabled: false)
            ]
        )
        XCTAssertFalse(engine.appManagedLowPowerMode)
    }

    func testTopUpOnceAutoCompletesAtFullCharge() {
        var engine = BatteryPolicyEngine()
        let config = ProtectionConfig(chargeLimitPercent: 80)

        let plugged = makeSnapshot(percentage: 80, isPluggedIn: true, isCharging: false)
        _ = engine.evaluate(snapshot: plugged, config: config)

        engine.startTopUp(currentSnapshot: plugged)
        let topUpActions = engine.evaluate(snapshot: plugged, config: config)
        XCTAssertEqual(topUpActions, [.applyChargeLimit(enabled: false, limitPercent: 100)])
        XCTAssertTrue(engine.topUpState.isActive)

        // Charging to 95% stays in top-up
        let charging95 = makeSnapshot(percentage: 95, isPluggedIn: true, isCharging: true)
        XCTAssertTrue(engine.evaluate(snapshot: charging95, config: config).isEmpty)
        XCTAssertTrue(engine.topUpState.isActive)

        // Reaches 99% -> auto-completes and restores 80% limit
        let full99 = makeSnapshot(percentage: 99, isPluggedIn: true, isCharging: true)
        let doneActions = engine.evaluate(snapshot: full99, config: config)
        XCTAssertEqual(
            doneActions,
            [
                .topUpCompleted(reason: .reachedFullCharge),
                .applyChargeLimit(enabled: true, limitPercent: 80)
            ]
        )
        XCTAssertFalse(engine.topUpState.isActive)
    }

    func testTopUpOnceAutoCompletesOnUnplugAfterSeeingAC() {
        var engine = BatteryPolicyEngine()
        let config = ProtectionConfig(chargeLimitPercent: 80)

        // Start top-up while unplugged -> arms top-up until AC is plugged and unplugged
        let unplugged75 = makeSnapshot(percentage: 75, isPluggedIn: false)
        _ = engine.evaluate(snapshot: unplugged75, config: config)
        engine.startTopUp(currentSnapshot: unplugged75)
        let startActions = engine.evaluate(snapshot: unplugged75, config: config)
        XCTAssertEqual(startActions, [.applyChargeLimit(enabled: false, limitPercent: 100)])
        XCTAssertTrue(engine.topUpState.isActive)

        // Plug in AC -> sawACPower becomes true
        let plugged85 = makeSnapshot(percentage: 85, isPluggedIn: true, isCharging: true)
        XCTAssertTrue(engine.evaluate(snapshot: plugged85, config: config).isEmpty)

        // Unplug before 100% -> restores 80% limit
        let unplugged88 = makeSnapshot(percentage: 88, isPluggedIn: false)
        let restoreActions = engine.evaluate(snapshot: unplugged88, config: config)
        XCTAssertEqual(
            restoreActions,
            [
                .topUpCompleted(reason: .unplugged),
                .applyChargeLimit(enabled: true, limitPercent: 80)
            ]
        )
        XCTAssertFalse(engine.topUpState.isActive)
    }

    func testLowPowerModeTriggersAt20AndUsesHysteresisAt25() {
        var engine = BatteryPolicyEngine()
        let config = ProtectionConfig(lowPowerThresholdPercent: 20)

        // At 21% on battery -> only charge limit, no LPM
        let snap21 = makeSnapshot(percentage: 21, isPluggedIn: false)
        XCTAssertEqual(
            engine.evaluate(snapshot: snap21, config: config),
            [.applyChargeLimit(enabled: true, limitPercent: 80)]
        )

        // Drops to 20% on battery -> triggers LPM ON
        let snap20 = makeSnapshot(percentage: 20, isPluggedIn: false)
        XCTAssertEqual(
            engine.evaluate(snapshot: snap20, config: config),
            [.setLowPowerMode(enabled: true)]
        )
        XCTAssertTrue(engine.appManagedLowPowerMode)

        // Confirm LPM is observed ON
        let snap20On = makeSnapshot(percentage: 20, isPluggedIn: false, isLowPowerModeEnabled: true)
        XCTAssertTrue(engine.evaluate(snapshot: snap20On, config: config).isEmpty)

        // Still at 24% on battery -> stays ON (hysteresis prevents flicker)
        let snap24On = makeSnapshot(percentage: 24, isPluggedIn: false, isLowPowerModeEnabled: true)
        XCTAssertTrue(engine.evaluate(snapshot: snap24On, config: config).isEmpty)

        // Reaches 25% -> auto turns OFF
        let snap25On = makeSnapshot(percentage: 25, isPluggedIn: false, isLowPowerModeEnabled: true)
        XCTAssertEqual(
            engine.evaluate(snapshot: snap25On, config: config),
            [.setLowPowerMode(enabled: false)]
        )
        XCTAssertFalse(engine.appManagedLowPowerMode)
    }

    func testLowPowerModeTurnsOffImmediatelyOnACPower() {
        var engine = BatteryPolicyEngine()
        let config = ProtectionConfig(lowPowerThresholdPercent: 20)

        _ = engine.evaluate(snapshot: makeSnapshot(percentage: 18, isPluggedIn: false), config: config)
        _ = engine.evaluate(
            snapshot: makeSnapshot(percentage: 18, isPluggedIn: false, isLowPowerModeEnabled: true),
            config: config
        )

        // Plug into AC at 18% -> immediately disables app-managed LPM
        let plugged18 = makeSnapshot(percentage: 18, isPluggedIn: true, isCharging: true, isLowPowerModeEnabled: true)
        XCTAssertEqual(
            engine.evaluate(snapshot: plugged18, config: config),
            [.setLowPowerMode(enabled: false)]
        )
        XCTAssertFalse(engine.appManagedLowPowerMode)
    }

    func testManualLowPowerModeIsNotDisabledByAppOnACPower() {
        var engine = BatteryPolicyEngine()
        let config = ProtectionConfig(lowPowerThresholdPercent: 20)

        // User manually turned LPM ON at 60%
        let manual60 = makeSnapshot(percentage: 60, isPluggedIn: false, isLowPowerModeEnabled: true)
        XCTAssertEqual(
            engine.evaluate(snapshot: manual60, config: config),
            [.applyChargeLimit(enabled: true, limitPercent: 80)]
        )
        XCTAssertFalse(engine.appManagedLowPowerMode)

        // User plugs into AC -> app must NOT turn off user's manual LPM
        let plugged60 = makeSnapshot(percentage: 60, isPluggedIn: true, isCharging: true, isLowPowerModeEnabled: true)
        XCTAssertTrue(engine.evaluate(snapshot: plugged60, config: config).isEmpty)
    }

    func testManualDisableDuringLowBatterySuppressesReactivationUntilRecovery() {
        var engine = BatteryPolicyEngine()
        let config = ProtectionConfig(lowPowerThresholdPercent: 20)

        // App activates LPM at 19%
        _ = engine.evaluate(snapshot: makeSnapshot(percentage: 19, isPluggedIn: false), config: config)
        // System confirms LPM ON
        _ = engine.evaluate(
            snapshot: makeSnapshot(percentage: 19, isPluggedIn: false, isLowPowerModeEnabled: true),
            config: config
        )

        // User manually turns LPM OFF while at 18% on battery
        let userDisabled18 = makeSnapshot(percentage: 18, isPluggedIn: false, isLowPowerModeEnabled: false)
        XCTAssertTrue(engine.evaluate(snapshot: userDisabled18, config: config).isEmpty)
        XCTAssertTrue(engine.userSuppressedLowPowerUntilRecovery)

        // Drops further to 15% -> still suppressed, does not fight the user
        let snap15 = makeSnapshot(percentage: 15, isPluggedIn: false, isLowPowerModeEnabled: false)
        XCTAssertTrue(engine.evaluate(snapshot: snap15, config: config).isEmpty)

        // Plugs in -> recovery clears suppression
        let plugged15 = makeSnapshot(percentage: 15, isPluggedIn: true, isCharging: true, isLowPowerModeEnabled: false)
        XCTAssertTrue(engine.evaluate(snapshot: plugged15, config: config).isEmpty)
        XCTAssertFalse(engine.userSuppressedLowPowerUntilRecovery)

        // Later drops back to 19% on battery -> triggers again cleanly
        let nextCycle19 = makeSnapshot(percentage: 19, isPluggedIn: false, isLowPowerModeEnabled: false)
        XCTAssertEqual(
            engine.evaluate(snapshot: nextCycle19, config: config),
            [.setLowPowerMode(enabled: true)]
        )
    }

    func testWakeReconciliationReEmitsChargeLimit() {
        var engine = BatteryPolicyEngine()
        let config = ProtectionConfig(chargeLimitPercent: 80)
        let snap = makeSnapshot(percentage: 78, isPluggedIn: true, isCharging: true)

        _ = engine.evaluate(snapshot: snap, config: config)
        let wakeActions = engine.reconcileAfterWake(snapshot: snap, config: config)
        XCTAssertEqual(wakeActions, [.applyChargeLimit(enabled: true, limitPercent: 80)])
    }
}
