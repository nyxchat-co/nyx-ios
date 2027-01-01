import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol

/// A live call shows that the caller's device is reachable now, so the device list its chat is
/// still owed goes to it at once and not behind the next frame. Only on the main device and below
/// Maximum.
public struct CallerListRelease: Sendable {
  /// The age below which an offer is live, not one replayed from the mediator's queue.
  static let liveMillis: Int64 = 10_000

  private let directory: DeviceDirectory
  private let outbox: MessageControlOutboxStore
  private let maximum: @Sendable () async -> Bool
  private let release: @Sendable (_ conversationId: String, _ recipient: String) async -> Void
  private let log = NyxLog(.chat)

  public init(
    directory: DeviceDirectory, outbox: MessageControlOutboxStore,
    maximum: @escaping @Sendable () async -> Bool,
    release: @escaping @Sendable (_ conversationId: String, _ recipient: String) async -> Void
  ) {
    self.directory = directory
    self.outbox = outbox
    self.maximum = maximum
    self.release = release
  }

  /// An offer from the device DID `caller` in `conversationId`, `ageMs` old.
  public func offered(conversationId: String, caller: String, ageMs: Int64) async {
    guard ageMs < Self.liveMillis else { return }
    do {
      guard try await directory.isMain(), await !maximum(),
        // Only a row that is there: a release with none would send the next one by itself
        try await outbox.queuedAt(
          kind: ControlOutboxKind.devices.rawValue, conversationId: conversationId,
          targetSenderDid: "", targetWireId: "", recipientDid: caller) != nil
      else { return }
      await release(conversationId, caller)
    } catch {
      log.warning("The caller's device list was not released (\(errorTypeName(error)))")
    }
  }
}
