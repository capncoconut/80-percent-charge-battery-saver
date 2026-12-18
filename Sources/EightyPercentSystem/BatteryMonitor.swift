import AppKit
import EightyPercentCore
import Foundation
import IOKit
import IOKit.ps

public enum BatteryReader {
    public static func readSnapshot() -> BatterySnapshot? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else {
            return nil
        }

        var batteryDesc: [String: Any]?
        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }
            if let type = desc[kIOPSTypeKey as String] as? String,
               type == kIOPSInternalBatteryType as String
            {
                batteryDesc = desc
                break
            }
        }

        guard let desc = batteryDesc else {
            return nil
        }

        let currentCapacity = desc[kIOPSCurrentCapacityKey as String] as? Int ?? 0
        let maxCapacity = desc[kIOPSMaxCapacityKey as String] as? Int ?? 100
        let percentage: Int
        if maxCapacity > 0 {
            percentage = min(max(Int((Double(currentCapacity) / Double(maxCapacity) * 100.0).rounded()), 0), 100)
        } else {
            percentage = min(max(currentCapacity, 0), 100)
        }

        let powerState = desc[kIOPSPowerSourceStateKey as String] as? String
        let isPluggedIn = (powerState == kIOPSACPowerValue as String)
        let isCharging = desc[kIOPSIsChargingKey as String] as? Bool ?? false
        let isCharged = desc[kIOPSIsChargedKey as String] as? Bool ?? false

        let rawTime: Int?
        if isCharging {
            rawTime = desc[kIOPSTimeToFullChargeKey as String] as? Int
        } else if !isPluggedIn {
            rawTime = desc[kIOPSTimeToEmptyKey as String] as? Int
        } else {
            rawTime = nil
        }
        let timeRemainingMinutes = (rawTime ?? -1) > 0 ? rawTime : nil

        let telemetry = readSmartBatteryTelemetry()
        let isLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

        return BatterySnapshot(
            percentage: percentage,
            isPluggedIn: isPluggedIn,
            isCharging: isCharging,
            isCharged: isCharged,
            timeRemainingMinutes: timeRemainingMinutes,
            cycleCount: telemetry.cycleCount,
            healthPercent: telemetry.healthPercent,
            temperatureCelsius: telemetry.temperatureCelsius,
            isLowPowerModeEnabled: isLowPower,
            timestamp: Date()
        )
    }

    private struct SmartBatteryTelemetry {
        let cycleCount: Int?
        let healthPercent: Int?
        let temperatureCelsius: Double?
    }

    private static func readSmartBatteryTelemetry() -> SmartBatteryTelemetry {
        let service = IOServiceGetMatchingService(
            kIOMainPortDefault,
            IOServiceMatching("AppleSmartBattery")
        )
        guard service != IO_OBJECT_NULL else {
            return SmartBatteryTelemetry(cycleCount: nil, healthPercent: nil, temperatureCelsius: nil)
        }
        defer { IOObjectRelease(service) }

        var unmanagedProps: Unmanaged<CFMutableDictionary>?
        let result = IORegistryEntryCreateCFProperties(service, &unmanagedProps, kCFAllocatorDefault, 0)
        guard result == KERN_SUCCESS,
              let props = unmanagedProps?.takeRetainedValue() as? [String: Any]
        else {
            return SmartBatteryTelemetry(cycleCount: nil, healthPercent: nil, temperatureCelsius: nil)
        }

        let cycleCount = props["CycleCount"] as? Int

        let designCapacity = props["DesignCapacity"] as? Int
        let rawMaxCapacity = (props["AppleRawMaxCapacity"] as? Int)
            ?? (props["NominalChargeCapacity"] as? Int)
        let healthPercent: Int?
        if let design = designCapacity, let maxCap = rawMaxCapacity, design > 0, maxCap > 0 {
            healthPercent = min(100, Int((Double(maxCap) / Double(design) * 100.0).rounded()))
        } else {
            healthPercent = nil
        }

        var tempCelsius: Double?
        if let virtualTemp = props["VirtualTemperature"] as? Int {
            let candidate = Double(virtualTemp) / 100.0
            if candidate >= -10.0 && candidate <= 95.0 {
                tempCelsius = candidate
            }
        }
        if tempCelsius == nil, let rawTemp = props["Temperature"] as? Int {
            let candidate: Double
            if rawTemp > 20_000 {
                candidate = (Double(rawTemp) / 100.0) - 273.15
            } else {
                candidate = (Double(rawTemp) / 10.0) - 273.15
            }
            if candidate >= -10.0 && candidate <= 95.0 {
                tempCelsius = candidate
            }
        }

        return SmartBatteryTelemetry(
            cycleCount: cycleCount,
            healthPercent: healthPercent,
            temperatureCelsius: tempCelsius
        )
    }
}

@MainActor
public final class BatteryMonitor {
    public var onSnapshot: ((BatterySnapshot) -> Void)?
    public var onWake: (() -> Void)?

    private var runLoopSource: CFRunLoopSource?
    private var fallbackTimer: Timer?
    private var powerStateObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var isStarted = false

    public init() {}

    public func start() {
        guard !isStarted else { return }
        isStarted = true

        // 1. IOKit.ps run-loop callback for immediate battery/AC changes
        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOPowerSourceCallbackType = { context in
            guard let context else { return }
            let monitor = Unmanaged<BatteryMonitor>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor in
                monitor.emitCurrentSnapshot()
            }
        }
        if let source = IOPSNotificationCreateRunLoopSource(callback, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            runLoopSource = source
        }

        // 2. Low Power Mode changes
        powerStateObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.emitCurrentSnapshot()
            }
        }

        // 3. System wake from sleep
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onWake?()
                self?.emitCurrentSnapshot()
            }
        }

        // 4. Gentle 30-second fallback timer for telemetry (temperature, etc.)
        fallbackTimer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.emitCurrentSnapshot()
            }
        }

        emitCurrentSnapshot()
    }

    public func stop() {
        guard isStarted else { return }
        isStarted = false

        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
            runLoopSource = nil
        }
        fallbackTimer?.invalidate()
        fallbackTimer = nil

        if let observer = powerStateObserver {
            NotificationCenter.default.removeObserver(observer)
            powerStateObserver = nil
        }
        if let observer = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            wakeObserver = nil
        }
    }

    public func refreshNow() {
        emitCurrentSnapshot()
    }

    private func emitCurrentSnapshot() {
        if let snapshot = BatteryReader.readSnapshot() {
            onSnapshot?(snapshot)
        }
    }
}
