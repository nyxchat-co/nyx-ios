import NyxNetwork
import NyxProtocol

/// The mediator's control plane as the push registrar uses it (`docs/protocols/push.md`,
/// "Registration"): the current connection's `push/1`, and one push frame sent and answered: the
/// port of nyx-android's `PushControl`. A seam over `MediatorControlClient`, so the registrar's
/// state machine is tested against every `ControlResult` without a socket.
public protocol PushControl: Sendable {
  /// True when the current connection's session lists `push/1`.
  func listsPush() -> Bool

  /// True when the current connection's session lists `apns/1`, which a mediator lists only when
  /// APNs is configured on it. Read afresh on each connection, since a server can gain it.
  func listsApns() -> Bool

  /// The id of the current authenticated connection, nil while there is none.
  func connectionID() -> Int?

  /// Sends a frame of `type` with the body `members` (and the connection's `session`) under `id`,
  /// only on a connection that lists `push/1`, and waits for its answer.
  ///
  /// - Throws: `CancellationError` when the calling task is cancelled; nothing else.
  func send(_ type: String, members: JSONObject, id: String) async throws -> ControlResult
}

/// `PushControl` over `MediatorControlClient`, which packs on an open Navia only and never opens
/// it, checks the lock deadline first, and sends nothing without `push/1` on the connection.
public struct MediatorPushControl: PushControl {
  private let client: MediatorControlClient

  public init(client: MediatorControlClient) {
    self.client = client
  }

  public func listsPush() -> Bool { client.lists(.push) }

  public func listsApns() -> Bool { client.lists(.apns) }

  public func connectionID() -> Int? { client.connection?.id }

  public func send(_ type: String, members: JSONObject, id: String) async throws -> ControlResult {
    try await client.request(type, requires: [.push], members: members, id: id)
  }
}
