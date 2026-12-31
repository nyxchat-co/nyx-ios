import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol

/// What a linked device holds to ring a contact's devices (navia's `docs/protocol.md`, 7.7,
/// `ring`): the main device derives `call_token(own root, callee)` for every DID of every contact,
/// as only it holds the root keys, and gives each linked device the ones it lacks.
public struct RingTokenSync: Sendable {
  /// `call_token(ownRoot, callee)`: `NaviaManager.callTokenIfOpen`, nil while Navia is closed.
  public typealias Derive = @Sendable (_ ownRoot: String, _ callee: String) async throws -> Data?

  private let store: DeviceStore
  private let directory: DeviceDirectory
  private let roots: OwnRoots
  private let outbox: SyncOutbox
  private let derive: Derive
  private let log = NyxLog(.chat)

  public init(
    store: DeviceStore, directory: DeviceDirectory, roots: OwnRoots, outbox: SyncOutbox,
    derive: @escaping Derive
  ) {
    self.store = store
    self.directory = directory
    self.roots = roots
    self.outbox = outbox
    self.derive = derive
  }

  /// Queues, for every linked device, the tokens of the contacts' DIDs it was not given yet, and
  /// sends them at once when `flush` is true. A token is derived only for a DID some device still
  /// lacks, and is marked given once its item is queued. A device that is not the main one gives
  /// nothing.
  ///
  /// A caller that runs inside a receive or a database transaction passes `flush: false`: the
  /// items leave with the next frame of the person or at connect.
  public func give(flush: Bool = true) async {
    do {
      guard try await directory.isMain() else { return }
      let linked = try await store.ownDevices().filter { !$0.main }
      if linked.isEmpty { return }
      var rootOf: [String: String] = [:]
      for chat in try await roots.direct() {
        for peer in chat.peers {
          for callee in [peer] + (try await directory.peerDevices(peer)) where rootOf[callee] == nil
          {
            rootOf[callee] = chat.root
          }
        }
      }
      let all = rootOf.keys.sorted()
      var owed: [(device: OwnDeviceRecord, callees: [String])] = []
      for device in linked {
        let callees = try await store.ringNotGiven(deviceId: device.id, among: all)
        if !callees.isEmpty { owed.append((device, callees)) }
      }
      var tokens: [String: Data] = [:]
      for callee in Set(owed.flatMap(\.callees)).sorted() {
        if let root = rootOf[callee], let token = try await derive(root, callee) {
          tokens[callee] = token
        }
      }
      for (device, callees) in owed {
        let ready = callees.filter { tokens[$0] != nil }
        if ready.isEmpty { continue }
        let queued = await outbox.queueFor(
          deviceId: device.id,
          items: ready.compactMap { callee in
            tokens[callee].map { RingItems.item(RingGift(callee: callee, token: $0)) }
          }, send: flush ? .unasked : .later)
        if queued { try await store.markRingGiven(deviceId: device.id, callees: ready) }
      }
    } catch {
      log.warning("Ring tokens were not given (\(errorTypeName(error)))")
    }
  }
}

/// A direct chat that has just become ACTIVE is a contact whose devices the linked devices have
/// not been given tokens for yet (navia's `docs/protocol.md`, 7.7, `ring`).
extension RingTokenSync: NewContactRings {
  public func contactActive(conversationId: String) async {
    await give(flush: false)
  }
}

/// Takes what the main device gives a linked device in `tokens` and `ring` items.
public struct DeviceGifts: DeviceTokenHooks {
  private let store: DeviceStore
  private let takeTokens: @Sendable (GivenTokens) async throws -> Void

  public init(
    store: DeviceStore, takeTokens: @escaping @Sendable (GivenTokens) async throws -> Void
  ) {
    self.store = store
    self.takeTokens = takeTokens
  }

  public func tokens(_ body: JSONObject) async throws {
    if let given = TokenItems.parse(body) { try await takeTokens(given) }
  }

  public func ring(_ body: JSONObject) async throws {
    guard let gift = RingItems.parse(body) else { return }
    try await store.putRingToken(callee: gift.callee, token: gift.token)
  }
}
