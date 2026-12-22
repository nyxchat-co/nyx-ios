import NyxFoundation
import NyxProtocol

/// Applies a `did-rebind`: the peer of a direct chat moves its side to a new mailbox DID. The
/// checks and the move are `DidRebindRepository`'s; this hands over the frames of that type and
/// lets the other types go by.
public final class IncomingDidRebindHandler: Sendable {
  private let repository: any DidRebindRepository

  public init(repository: any DidRebindRepository) {
    self.repository = repository
  }

  /// - Throws: `CancellationError`, and what the move throws, which the inbound journal runs again.
  public func handleMessage(_ message: String) async throws {
    guard let json = try? JSONObject(parsing: message),
      json.optString("type", fallback: "").isSameText(as: DIDCommType.didRebind.rawValue)
    else { return }
    try await repository.applyDidRebind(messageJson: message)
  }
}

/// What applying a `did-rebind` needs of the data layer.
public protocol DidRebindRepository: Sendable {
  /// Applies the rebind `messageJson` carries, or drops it with a log line that names no DID.
  ///
  /// - Throws: `CancellationError`, and a failure of the move that a later run can succeed at.
  func applyDidRebind(messageJson: String) async throws
}
