import Foundation

@MainActor
protocol CompanionSocket: AnyObject {
    var statusCode: Int? { get }
    func open() async throws
    func send(_ text: String) async throws
    func receive() async throws -> Data
    func close()
}

@MainActor
final class SystemCompanionSocket: CompanionSocket {
    private let task: URLSessionWebSocketTask
    init(_ task: URLSessionWebSocketTask) { self.task = task; task.maximumMessageSize = 128 * 1024 }
    var statusCode: Int? { (task.response as? HTTPURLResponse)?.statusCode }
    func open() async throws {
        task.resume()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            task.sendPing { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
    }
    func send(_ text: String) async throws { try await task.send(.string(text)) }
    func receive() async throws -> Data {
        switch try await task.receive() {
        case .data(let bytes): return bytes
        case .string(let text): return Data(text.utf8)
        @unknown default: return Data()
        }
    }
    func close() { task.cancel(with: .goingAway, reason: nil) }
}

enum MeetingConnectionFailure: LocalizedError {
    case protectedStorage
    var errorDescription: String? { "AMOS could not save the protected meeting buffer. Check available iPhone storage and try again." }
}

#if DEBUG
/// Startup stages and numeric transport errors only; never credentials or conversation content.
func startupDiagnostic(_ message: String) {
    let bytes = Data((message + "\n").utf8)
    try? FileHandle.standardError.write(contentsOf: bytes)
    let url = URL.cachesDirectory.appending(path: "AMOSStartup.log")
    var existing = (try? Data(contentsOf: url)) ?? Data()
    if existing.count > 32_768 { existing = Data() }
    existing.append(bytes)
    try? existing.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
}
#endif
