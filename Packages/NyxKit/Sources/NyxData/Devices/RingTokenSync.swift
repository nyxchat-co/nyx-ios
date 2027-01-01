import Foundation
@preconcurrency import Navia
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol

/// What a linked device holds to ring a contact's devices (navia's `docs/protocol.md`, 7.7,
/// `ring`): the main device derives `call_token(own root, callee)` for every DID of every contact,
/// as only it holds the root keys, and gives each linked device the ones it lacks. A device that
/// may not be told of a chat's root (`OwnDeviceLists.hears`) is given none of that chat's.
public struct RingTokenSync: Sendable {
  /// `call_token(ownRoot, callee)`: `NaviaManager.callTokenIfOpen`, nil while Navia is closed.
  public typealias Derive = @Sendable (_ ownRoot: String, _ callee: String) async throws -> Data?

  /// The backup name of the privacy level in force, nil while that is a guess.
  public typealias Level = @Sendable () -> String?

  private let store: DeviceStore
  private let directory: DeviceDirectory
  private let roots: OwnRoots
  private let outbox: SyncOutbox
  private let level: Level
  private let isMailbox: OwnDeviceLists.IsMailbox
  private let derive: Derive
  private let log = NyxLog(.chat)

  public init(
    store: DeviceStore, directory: DeviceDirectory, roots: OwnRoots, outbox: SyncOutbox,
    level: @escaping Level = { nil }, isMailbox: @escaping OwnDeviceLists.IsMailbox,
    derive: @escaping Derive
  ) {
    self.store = store
    self.directory = directory
    self.roots = roots
    self.outbox = outbox
    self.level = level
    self.isMailbox = isMailbox
    self.derive = derive
  }

  /// Queues, for every linked device, the tokens of the contacts' DIDs it was not given yet, and
  /// sends them at once when `flush` is true. A token is derived only for a DID some device still
  /// lacks, and is marked given once its item is queued. A device that is not the main one gives
  /// nothing.
  ///
  /// A caller that runs inside a receive or a database transaction passes `flush: false`: the
  /// items leave with the next frame of the person or at connect. With `ofMove` they come of a
  /// move of ours, and at Maximum wait as its lists do (`SyncOutbox.Send.swept`).
  ///
  /// - Returns: false when a token a device lacks was not queued for it and could be another time.
  ///   One the keys can never make is not such a token.
  @discardableResult
  public func give(flush: Bool = true, ofMove: Bool = false) async -> Bool {
    do {
      guard try await directory.isMain() else { return true }
      let linked = try await store.ownDevices().filter { !$0.main }
      if linked.isEmpty { return true }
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
        var callees: [String] = []
        for callee in try await store.ringNotGiven(deviceId: device.id, among: all) {
          if let root = rootOf[callee],
            try await OwnDeviceLists.hears(device, of: root, isMailbox: isMailbox)
          {
            callees.append(callee)
          }
        }
        if !callees.isEmpty { owed.append((device, callees)) }
      }
      var tokens: [String: Data] = [:]
      var complete = true
      for callee in Set(owed.flatMap(\.callees)).sorted() {
        guard let root = rootOf[callee] else { continue }
        do {
          let token = try await derive(root, callee)
          tokens[callee] = token
          if token == nil { complete = false }
        } catch let error as DidCommError {
          if case .DatabaseError = error { complete = false }
          log.warning("A ring token was not derived (\(errorTypeName(error)))")
        }
      }
      for (device, callees) in owed {
        let ready = callees.filter { tokens[$0] != nil }
        if ready.isEmpty { continue }
        let queued = await outbox.queueFor(
          deviceId: device.id,
          items: ready.compactMap { callee in
            tokens[callee].map { RingItems.item(RingGift(callee: callee, token: $0)) }
          }, send: ofMove ? .swept : flush ? .unasked : .later)
        if queued {
          try await store.markRingGiven(deviceId: device.id, callees: ready)
        } else {
          complete = false
        }
      }
      return complete
    } catch {
      log.warning("Ring tokens were not given (\(errorTypeName(error)))")
      return false
    }
  }

  /// The linked device `deviceId` is heard to run an app that keeps ring tokens, so what was given
  /// to it before may be lost: it is queued the account's name and level, then the tokens of every
  /// chat, once. Nothing is sent here. Not noted as done while storage fails, so that the next time
  /// it is heard does it again.
  public func giveAgain(deviceId: String) async {
    do {
      guard try await directory.isMain(),
        try await store.ownDevices().contains(where: { $0.id == deviceId && !$0.main }),
        try await !store.gaveRingsAgain(deviceId: deviceId)
      else { return }
      // Ahead of the tokens, so that it is not behind one in the queue
      let told = await outbox.queueSettingsAgain(deviceId: deviceId, levelInForce: level())
      try await store.forgetRingGiven(deviceIds: [deviceId])
      if await give(flush: false), told { try await store.noteRingsAgain(deviceId: deviceId) }
    } catch {
      log.warning("Ring tokens were not given again (\(errorTypeName(error)))")
    }
  }

  /// A move of ours made the pair of the chat of `root` new, so the tokens the linked devices hold
  /// ring nobody there: that they were given is forgotten, and the next `give` gives them. Only for
  /// a device `giveAgain` has done, as any other is given all of them by it. Called with the move,
  /// so it derives and queues nothing.
  public func forgetGiven(movedRoot root: String) async {
    do {
      let heard = try await store.devicesGivenRingsAgain()
      if heard.isEmpty { return }
      var callees: [String] = []
      for chat in try await roots.direct() where chat.root == root {
        for peer in chat.peers {
          callees += [peer] + (try await directory.peerDevices(peer))
        }
      }
      try await store.forgetRingGiven(deviceIds: heard, callees: callees)
    } catch {
      // The move stands: every device is then given all of them when next heard
      log.warning("Ring tokens of a move were not forgotten (\(errorTypeName(error)))")
      try? await store.forgetRingsAgain()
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
