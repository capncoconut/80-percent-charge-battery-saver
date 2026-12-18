import EightyPercentCore
import Foundation

public enum HelperClientError: LocalizedError, Sendable {
    case connectionUnavailable
    case remoteError(String)
    case decodingFailed
    case timeout

    public var errorDescription: String? {
        switch self {
        case .connectionUnavailable:
            return "Unable to connect to the 80Percent privileged helper daemon."
        case .remoteError(let message):
            return message
        case .decodingFailed:
            return "Failed to decode diagnostics from the helper daemon."
        case .timeout:
            return "Timed out waiting for the helper daemon to respond."
        }
    }
}

private final class ResumeGuard<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?

    init(_ continuation: CheckedContinuation<T, Error>) {
        self.continuation = continuation
    }

    func resume(returning value: T) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(returning: value)
    }

    func resume(throwing error: Error) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(throwing: error)
    }
}

public final class HelperXPCClient: @unchecked Sendable {
    private let lock = NSLock()
    private var connection: NSXPCConnection?

    public init() {}

    deinit {
        invalidate()
    }

    public func invalidate() {
        lock.lock()
        let conn = connection
        connection = nil
        lock.unlock()
        conn?.invalidate()
    }

    private func getConnection() -> NSXPCConnection {
        lock.lock()
        defer { lock.unlock() }

        if let existing = connection {
            return existing
        }

        let conn = NSXPCConnection(
            machServiceName: HelperConstants.machServiceName,
            options: .privileged
        )
        conn.remoteObjectInterface = NSXPCInterface(with: EightyPercentHelperProtocol.self)
        conn.interruptionHandler = { [weak self] in
            self?.clearConnection()
        }
        conn.invalidationHandler = { [weak self] in
            self?.clearConnection()
        }
        conn.resume()
        connection = conn
        return conn
    }

    private func clearConnection() {
        lock.lock()
        connection = nil
        lock.unlock()
    }

    public func ping() async throws -> String {
        try await invokeWithTimeout { proxy, guardBox in
            proxy.ping { version in
                guardBox.resume(returning: version)
            }
        }
    }

    public func setChargeLimit(enabled: Bool, limitPercent: Int) async throws {
        try await invokeWithTimeout { proxy, guardBox in
            proxy.setChargeLimit(enabled: enabled, limitPercent: limitPercent) { success, errorMsg in
                if success {
                    guardBox.resume(returning: ())
                } else {
                    guardBox.resume(throwing: HelperClientError.remoteError(errorMsg ?? "Charge limit command failed."))
                }
            }
        }
    }

    public func setLowPowerMode(enabled: Bool) async throws {
        try await invokeWithTimeout { proxy, guardBox in
            proxy.setLowPowerMode(enabled: enabled) { success, errorMsg in
                if success {
                    guardBox.resume(returning: ())
                } else {
                    guardBox.resume(throwing: HelperClientError.remoteError(errorMsg ?? "Low Power Mode command failed."))
                }
            }
        }
    }

    public func getDiagnostics() async throws -> HelperDiagnostics {
        let data: Data = try await invokeWithTimeout { proxy, guardBox in
            proxy.getDiagnostics { data, errorMsg in
                if let data {
                    guardBox.resume(returning: data)
                } else {
                    guardBox.resume(throwing: HelperClientError.remoteError(errorMsg ?? "Diagnostics unavailable."))
                }
            }
        }
        guard let decoded = try? JSONDecoder().decode(HelperDiagnostics.self, from: data) else {
            throw HelperClientError.decodingFailed
        }
        return decoded
    }

    private func invokeWithTimeout<T: Sendable>(
        timeoutSeconds: Double = 5.0,
        _ body: @escaping (EightyPercentHelperProtocol, ResumeGuard<T>) -> Void
    ) async throws -> T {
        let conn = getConnection()
        return try await withCheckedThrowingContinuation { continuation in
            let guardBox = ResumeGuard(continuation)

            let proxy = conn.remoteObjectProxyWithErrorHandler { [weak self] error in
                self?.clearConnection()
                guardBox.resume(throwing: HelperClientError.remoteError(error.localizedDescription))
            } as? EightyPercentHelperProtocol

            guard let proxy else {
                guardBox.resume(throwing: HelperClientError.connectionUnavailable)
                return
            }

            DispatchQueue.global().asyncAfter(deadline: .now() + timeoutSeconds) {
                guardBox.resume(throwing: HelperClientError.timeout)
            }

            body(proxy, guardBox)
        }
    }
}
