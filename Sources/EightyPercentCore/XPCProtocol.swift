import Foundation

public enum HelperConstants {
    public static let machServiceName = "com.eightypercent.helper"
    public static let plistName = "com.eightypercent.helper.plist"
    public static let appBundleID = "com.eightypercent.app"
    public static let helperVersion = "1.0.0"
}

@objc(EightyPercentHelperProtocol)
public protocol EightyPercentHelperProtocol {
    func setChargeLimit(
        enabled: Bool,
        limitPercent: Int,
        withReply reply: @escaping @Sendable (Bool, String?) -> Void
    )
    func setLowPowerMode(
        enabled: Bool,
        withReply reply: @escaping @Sendable (Bool, String?) -> Void
    )
    func getDiagnostics(
        withReply reply: @escaping @Sendable (Data?, String?) -> Void
    )
    func ping(
        withReply reply: @escaping @Sendable (String) -> Void
    )
}
