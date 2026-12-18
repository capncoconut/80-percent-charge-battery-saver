import Foundation

public struct BatterySnapshot: Codable, Equatable, Sendable {
    public let percentage: Int
    public let isPluggedIn: Bool
    public let isCharging: Bool
    public let isCharged: Bool
    public let timeRemainingMinutes: Int?
    public let cycleCount: Int?
    public let healthPercent: Int?
    public let temperatureCelsius: Double?
    public let isLowPowerModeEnabled: Bool
    public let timestamp: Date

    public init(
        percentage: Int,
        isPluggedIn: Bool,
        isCharging: Bool,
        isCharged: Bool = false,
        timeRemainingMinutes: Int? = nil,
        cycleCount: Int? = nil,
        healthPercent: Int? = nil,
        temperatureCelsius: Double? = nil,
        isLowPowerModeEnabled: Bool = false,
        timestamp: Date = Date()
    ) {
        self.percentage = min(max(percentage, 0), 100)
        self.isPluggedIn = isPluggedIn
        self.isCharging = isCharging
        self.isCharged = isCharged
        self.timeRemainingMinutes = timeRemainingMinutes
        self.cycleCount = cycleCount
        self.healthPercent = healthPercent
        self.temperatureCelsius = temperatureCelsius
        self.isLowPowerModeEnabled = isLowPowerModeEnabled
        self.timestamp = timestamp
    }
}

public struct ProtectionConfig: Codable, Equatable, Sendable {
    public static let chargeLimitRange: ClosedRange<Int> = 60...95
    public static let lowPowerThresholdRange: ClosedRange<Int> = 10...35
    public static let lowPowerHysteresisDelta: Int = 5

    public var isProtectionEnabled: Bool
    public var chargeLimitPercent: Int {
        didSet {
            chargeLimitPercent = Self.clamp(chargeLimitPercent, to: Self.chargeLimitRange)
        }
    }
    public var isAutoLowPowerEnabled: Bool
    public var lowPowerThresholdPercent: Int {
        didSet {
            lowPowerThresholdPercent = Self.clamp(lowPowerThresholdPercent, to: Self.lowPowerThresholdRange)
        }
    }

    public var lowPowerRecoveryPercent: Int {
        min(lowPowerThresholdPercent + Self.lowPowerHysteresisDelta, 95)
    }

    public init(
        isProtectionEnabled: Bool = true,
        chargeLimitPercent: Int = 80,
        isAutoLowPowerEnabled: Bool = true,
        lowPowerThresholdPercent: Int = 20
    ) {
        self.isProtectionEnabled = isProtectionEnabled
        self.chargeLimitPercent = Self.clamp(chargeLimitPercent, to: Self.chargeLimitRange)
        self.isAutoLowPowerEnabled = isAutoLowPowerEnabled
        self.lowPowerThresholdPercent = Self.clamp(lowPowerThresholdPercent, to: Self.lowPowerThresholdRange)
    }

    private static func clamp(_ value: Int, to range: ClosedRange<Int>) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
    }
}

public struct ChargeLimitStatus: Codable, Equatable, Sendable {
    public let isLimitActive: Bool
    public let effectiveLimitPercent: Int
    public let backendName: String
    public let lastError: String?

    public init(
        isLimitActive: Bool,
        effectiveLimitPercent: Int,
        backendName: String,
        lastError: String? = nil
    ) {
        self.isLimitActive = isLimitActive
        self.effectiveLimitPercent = effectiveLimitPercent
        self.backendName = backendName
        self.lastError = lastError
    }
}

public struct HelperDiagnostics: Codable, Equatable, Sendable {
    public let helperVersion: String
    public let uid: UInt32
    public let activeBackend: String
    public let macOSVersion: String
    public let isLowPowerModeEnabled: Bool
    public let chargeLimitStatus: ChargeLimitStatus

    public init(
        helperVersion: String,
        uid: UInt32,
        activeBackend: String,
        macOSVersion: String,
        isLowPowerModeEnabled: Bool,
        chargeLimitStatus: ChargeLimitStatus
    ) {
        self.helperVersion = helperVersion
        self.uid = uid
        self.activeBackend = activeBackend
        self.macOSVersion = macOSVersion
        self.isLowPowerModeEnabled = isLowPowerModeEnabled
        self.chargeLimitStatus = chargeLimitStatus
    }
}
