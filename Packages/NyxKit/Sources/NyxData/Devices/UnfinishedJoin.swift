import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol

/// Undoes a join that did not finish: the main device is told that this device left, and nothing of
/// the account stays here. nyx-android's `UnfinishedJoin`.
public struct UnfinishedJoin: Sendable {
  static let retry: Duration = .seconds(2)

  private let store: DeviceStore
  private let transport: any DeviceLinkTransport
  private let outbox: SyncOutbox
  private let owed: OwedUnlinks
  private let roots: OwnRoots
  private let marker: any JoinMarker
  private let confirmation: JoinConfirmation
  private let recovery: any RestoreRecovery
  private let isSetupComplete: @Sendable () async throws -> Bool
  private let leaver: @Sendable () async -> any DeviceLeaver
  private let sleeper: any Clock<Duration>
  private let log = NyxLog(.chat)

  public init(
    store: DeviceStore, transport: any DeviceLinkTransport, outbox: SyncOutbox, owed: OwedUnlinks,
    roots: OwnRoots, marker: any JoinMarker, confirmation: JoinConfirmation,
    recovery: any RestoreRecovery,
    isSetupComplete: @escaping @Sendable () async throws -> Bool,
    leaver: @escaping @Sendable () async -> any DeviceLeaver,
    sleeper: any Clock<Duration> = ContinuousClock()
  ) {
    self.store = store
    self.transport = transport
    self.outbox = outbox
    self.owed = owed
    self.roots = roots
    self.marker = marker
    self.confirmation = confirmation
    self.recovery = recovery
    self.isSetupComplete = isSetupComplete
    self.leaver = leaver
    self.sleeper = sleeper
  }

  /// Whether the database agrees with a mark at `stage` that a join is under way here. The mark
  /// alone decides nothing: it may have outlasted its join, and an install that has an account of
  /// its own, or is on the lists of its main device, is not to be undone.
  func isUnderWay(_ stage: JoinStage) async throws -> Bool {
    switch stage {
    case .code, .paired:
      if try await isSetupComplete() { return false }
      return try await roots.all().isEmpty
    case .filed:
      guard try await hasMainDevice() else { return false }
      if recovery.isPending() { return true }
      if try await !isSetupComplete() { return true }
      return try await !confirmation.wasComplete()
    }
  }

  private func hasMainDevice() async throws -> Bool {
    try await store.ownDevices().contains { $0.main && !$0.linkPeerDid.isEmpty }
  }

  /// Drops the pair with the main device before anything was filed. One that was made owes it a
  /// `left`; one that only waited is retired. Its level goes too: the main device tells it ahead of
  /// the snapshot.
  func dropPair() async throws {
    for pair in try await store.ownDevices() where pair.main {
      if !pair.linkPeerDid.isEmpty { try await store.oweUnlink(pair) }
      try await store.deleteOwnDevice(id: pair.id)
      if pair.linkPeerDid.isEmpty {
        await transport.retire(ourDid: pair.linkOurDid, peerDid: pair.linkPeerDid)
      }
    }
    try await store.forgetMainSettings()
  }

  /// Sends the `left` that `dropPair` owes; what does not go now goes at the next connect.
  func tellLeft() async { await owed.tellMain() }

  /// What the `unlink` of a complete join does: this install leaves the account.
  func leave() async { await leaver().leave(notice: nil) }

  /// Whether an import that failed took back all it filed.
  func isUntouched() async throws -> Bool {
    if recovery.isPending() { return false }
    return try await !isSetupComplete()
  }

  /// Closes the DIDs this device made and erases it; the app starts again on Welcome, which says
  /// why. `tell` is false when the main device ended the link itself, which ends it for a device on
  /// its lists too. False when no join is under way here: then only the mark goes.
  ///
  /// - Throws: `CancellationError` only.
  func erase(tell: Bool, problem: JoinProblem?) async throws -> Bool {
    // What the database says, asked until it answers: neither answer may be guessed
    var underWay: Bool?
    while underWay == nil {
      do {
        underWay = tell ? try await isUnderWay(.filed) : try await hasMainDevice()
      } catch {
        log.warning("A join to undo was not read: \(errorTypeName(error))")
        try await sleeper.sleep(for: Self.retry)
      }
    }
    guard underWay == true else {
      try? marker.finish()
      return false
    }
    if tell { await sayLeft() }
    let notice: ErasedNotice = problem == .noSpace ? .linkNoSpace : .linkUnfinished
    while true {
      try Task.checkCancellation()
      await leaver().leave(notice: notice)
      do {
        if try marker.stage() == nil { return true }
      } catch {
        log.warning("The mark of a join was not read: \(errorTypeName(error))")
      }
      try await sleeper.sleep(for: Self.retry)
    }
  }

  private func sayLeft() async {
    guard
      let main = try? await store.ownDevices().first(where: { $0.main && !$0.linkPeerDid.isEmpty })
    else { return }
    let outbox = outbox
    let sleeper = sleeper
    _ = await bounded(LinkCodec.leftNotice, on: sleeper) {
      while !Task.isCancelled {
        // An item that is queued already is only sent again. One that was not stored was not sent,
        // though nothing is owed then
        let queued = await outbox.queueFor(deviceId: main.id, items: [LinkItems.bare(.left)])
        if queued, await outbox.nothingOwedTo(deviceId: main.id) { break }
        guard (try? await sleeper.sleep(for: Self.retry)) != nil else { break }
      }
      return true
    }
  }
}
