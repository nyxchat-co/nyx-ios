import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxPersistence
import NyxProtocol

/// Links a new device to this account, from the main device (navia's `docs/protocol.md`, 7.6,
/// "Link code", and 7.7, "Linking, in order"): nyx-android's `LinkDeviceUseCase`.
///
/// `check(_:)` reads the code the new device shows and refuses what the rules refuse, before
/// anything is asked of the user; the screen then asks for the PIN and calls `link(_:)`. `link(_:)`
/// mints our half of the link pair, starts a session to the new device from the code and sends
/// `link`. The new device answers `link-accept`, which `accepted(peerDid:_:)` takes, and the
/// snapshot follows (`SnapshotSender`). The camera read of the new device's screen is what
/// authenticates its keys.
public actor LinkDeviceUseCase {
  private static let poll: Duration = .seconds(5)

  /// Where the link stands; the screen reads it.
  public nonisolated let stage = StateCell<LinkStage>(.idle)

  private let env: any LinkEnvironment
  private let transport: any DeviceLinkTransport
  private let store: DeviceStore
  private let directory: DeviceDirectory
  private let snapshots: SnapshotSender
  private let outbox: SyncOutbox
  private let roots: OwnRoots
  private let unlink: UnlinkDeviceUseCase
  private let pending: any PendingLinkStore
  private let isolated: any IsolatedMailboxes
  private let sleeper: any Clock<Duration>
  private let log = NyxLog(.chat)

  private var current: OwnDeviceRecord?
  private var watch: Task<Void, Never>?
  private var reported: String?
  private var joinerAtMaximum = false
  private var toldNonce: String?

  /// The send of the last `link-refused`, which a test waits for.
  private(set) var refusal: Task<Void, Never>?

  public init(
    env: any LinkEnvironment, transport: any DeviceLinkTransport, store: DeviceStore,
    directory: DeviceDirectory, snapshots: SnapshotSender, outbox: SyncOutbox, roots: OwnRoots,
    unlink: UnlinkDeviceUseCase, pending: any PendingLinkStore,
    isolated: any IsolatedMailboxes, sleeper: any Clock<Duration> = ContinuousClock()
  ) {
    self.unlink = unlink
    self.pending = pending
    self.isolated = isolated
    self.env = env
    self.transport = transport
    self.store = store
    self.directory = directory
    self.snapshots = snapshots
    self.outbox = outbox
    self.roots = roots
    self.sleeper = sleeper
  }

  /// Reads the code. A refusal that the device showing the code is told of is not given here: it
  /// is said once the person has stepped up with the PIN, by `link(_:)`, so a camera read sends
  /// nothing.
  public func check(_ text: String) async -> LinkCheck {
    guard let code = LinkCodec.parse(text) else { return .notACode }
    if let refusal = await rulesAgainst(code), !LinkRefusal.told.contains(refusal) {
      return .refused(refusal)
    }
    return .ok(code)
  }

  public func link(_ code: LinkCode) async -> LinkOutcome {
    if let refusal = await rulesAgainst(code) {
      tellRefused(code, refusal)
      return .refused(refusal)
    }
    guard let ourDid = await transport.mintLinkDid() else { return .failed }
    // The row comes first, so the device's frames find their pair; the nonce is its id, and what
    // the accept is checked against
    let device = OwnDeviceRecord(
      id: code.nonce, name: "", platform: code.platform, main: false, linkOurDid: ourDid,
      linkPeerDid: code.did)
    joinerAtMaximum = code.level == .maximum
    do {
      try mark(device, sent: false)
    } catch {
      await transport.retire(ourDid: ourDid, peerDid: code.did)
      return .failed
    }
    current = device
    reported = nil
    stage.value = .waiting
    do {
      try await store.putOwnDevice(device)
      Diag.event(.deviceLink, (.outcome, 0))
    } catch {
      await undo(device, then: .idle)
      return .failed
    }
    let sent = await withTimeout(LinkCodec.acceptTimeout) { [transport, env] in
      guard await transport.advertiseLink(ourDid),
        await transport.startSession(ourDid: ourDid, peerDid: code.did, keys: code.keys)
      else { return WireResult.refused }
      let body = NyxProtocol.LinkBody(nonce: code.nonce, name: env.deviceName())
      return await transport.send(
        envelope: NyxProtocol.LinkBody.frameOf(body, from: ourDid, to: code.did), ourDid: ourDid,
        peerDid: code.did)
    }
    guard sent == .acked || sent == .unconfirmed, !Task.isCancelled else {
      await undo(device, then: .idle)
      return .failed
    }
    watch = Task { await supervise(device) }
    return .linked
  }

  /// The erase of the phone: the graph lives on, and the link under way was of the account that is
  /// going. Its rows went with the database, so there is nothing to undo.
  public func forget() {
    watch?.cancel()
    watch = nil
    refusal?.cancel()
    refusal = nil
    current = nil
    reported = nil
    toldNonce = nil
    joinerAtMaximum = false
    stage.value = .idle
  }

  /// Ends the link by hand: the snapshot stops, the pair is dropped and the screen is back to its
  /// start. A device that is on a list is linked, and stays.
  public func cancel() async {
    guard let device = current else { return }
    watch?.cancel()
    if await isOnTheAccount(device) {
      finish(device)
    } else {
      await undo(device, then: .idle)
    }
  }

  /// Takes up a link that nothing follows any more, since the process ended or its session closed:
  /// a device that is on a list is linked, a snapshot that was not queued whole can never be filed,
  /// and any other is watched to its end. `did` is the mailbox whose link came up, nil for the main
  /// connection: ending a link writes on its pair, which a mailbox allows on its own link only.
  public func resume(onLink did: String? = nil) async {
    guard current == nil, let mark = try? pending.get(),
      let own = try? await store.ownDevices()
    else { return }
    guard let device = own.first(where: { !$0.main && mark.isOf($0.id) }) else {
      // Not the mark of a link that began while the rows were read
      if current == nil, (try? pending.get()) == mark { try? pending.clear() }
      return
    }
    if let did {
      guard device.linkOurDid.utf8.elementsEqual(did.utf8) else { return }
    } else if await isolated.isIsolated(device.linkOurDid) {
      return
    }
    guard current == nil else { return }
    current = device
    joinerAtMaximum = mark.atMaximum
    if await isOnTheAccount(device) { return finish(device) }
    guard mark.sent else { return await fail(device) }
    guard current?.id == device.id else { return }
    stage.value = .sending
    watch = Task { await supervise(device) }
  }

  /// The linked device `deviceId` left. The link it was made by is over, where that is still the
  /// one under way.
  public func left(deviceId: String) {
    guard current?.id == deviceId else { return }
    current = nil
    watch?.cancel()
    try? pending.clear()
    stage.value = .failed
  }

  /// The screen showed the failure.
  public func failureShown() {
    if stage.value == .failed { stage.value = .idle }
  }

  /// A pair that was scanned and never answered, left behind by a process that ended mid-link, is
  /// dropped.
  public func dropStale() async {
    guard !stage.value.active else { return }
    for device in (try? await store.ownDevices()) ?? [] where !device.main && device.name.isEmpty {
      try? await store.deleteOwnDevice(id: device.id)
      await transport.retire(ourDid: device.linkOurDid, peerDid: device.linkPeerDid)
    }
  }

  /// The linked device `deviceId` told us of the first DID it made: it has filed the snapshot.
  public func deviceReady(_ deviceId: String) {
    reported = deviceId
  }

  /// The new device answered `accept` from its link DID `peerDid`: it is named, and its snapshot
  /// goes out.
  public func accepted(peerDid: String, _ accept: LinkAcceptBody) async {
    guard let device = try? await store.ownDevice(peerLinkDid: peerDid), device.id == accept.nonce,
      !device.main, device.name.isEmpty, current?.id == device.id
    else {
      log.debug("A link-accept that does not match a pending device dropped")
      return
    }
    let name = accept.name.isEmpty ? accept.platform : accept.name
    // Ahead of the name, which tells the outbox that the device answered and may be sent what is
    // said in the chats
    await outbox.snapshotBegins(deviceId: device.id)
    await noteCarried()
    // Ahead of the name, which puts the device on the screen. Unstored, its row asks for an update
    // until the first closing is in
    if accept.closings { try? await store.noteGivesClosings(id: device.id) }
    guard
      (try? await store.nameOwnDevice(id: device.id, name: name, platform: accept.platform))
        == true
    else { return }
    Diag.event(.deviceLink, (.outcome, 0))
    guard current?.id == device.id else { return }
    if stage.value == .waiting { stage.value = .preparing }
    // The new device may lower no further than this one, so it is told the level. Queued first:
    // the snapshot's send takes it along
    await outbox.tellLevel((await env.level()).backupName)
    // A mark that stays as it was only costs the link when the process ends before the device is
    // on a list
    let onQueued: @Sendable () -> Void = { [pending, atMaximum = joinerAtMaximum, id = device.id] in
      guard (try? pending.get())?.isOf(id) == true else { return }
      try? pending.put(
        PendingLink(deviceMark: PendingLink.mark(of: id), atMaximum: atMaximum, sent: true))
    }
    guard await snapshots.send(deviceId: device.id, onQueued: onQueued) else {
      log.warning("The snapshot of a new device could not be made")
      if let current { await undo(current, then: .failed) }
      return
    }
    if current?.id == device.id && stage.value == .preparing { stage.value = .sending }
  }

  /// The snapshot carries the chats there are now: the devices count as told of them.
  private func noteCarried() async {
    for chat in (try? await roots.all()) ?? [] {
      await outbox.noteTold(chat.conversationId, waiting: false)
    }
    for chat in (try? await roots.waiting()) ?? [] {
      await outbox.noteTold(chat.conversationId, waiting: true)
    }
  }

  private func supervise(_ device: OwnDeviceRecord) async {
    var quiet = Duration.zero
    var at = stage.value
    var owed = -1
    while !Task.isCancelled {
      guard (try? await sleeper.sleep(for: Self.poll)) != nil else { return }
      quiet += Self.poll
      let now = stage.value
      guard now.active, current?.id == device.id else { return }
      if now != at {
        at = now
        quiet = .zero
      }
      if now != .waiting, await isOnTheAccount(device) { return finish(device) }
      switch now {
      case .waiting:
        if quiet >= LinkCodec.acceptTimeout { return await fail(device) }
      case .sending:
        // A queue that cannot be read neither emptied nor moved
        let left = await outbox.owedCount(deviceId: device.id)
        if left == 0 {
          if stage.value == .sending { stage.value = .settling }
        } else if let left, left != owed {
          owed = left
          quiet = .zero
        } else if quiet >= LinkCodec.snapshotStall {
          return await fail(device)
        }
      case .settling:
        if await hasNothingToReport() { return finish(device) }
        if quiet >= LinkCodec.readyTimeout { return await fail(device) }
      default: break
      }
    }
  }

  /// The new device told of a DID of its own, or a list we signed names one.
  private func isOnTheAccount(_ device: OwnDeviceRecord) async -> Bool {
    if reported == device.id { return true }
    return ((try? await store.devices(ownedBy: device.id)) ?? []).isEmpty == false
  }

  /// The new device has nothing to report: it is at Maximum, where DIDs are made slowly, or the
  /// account has no chat.
  private func hasNothingToReport() async -> Bool {
    if joinerAtMaximum { return true }
    return (try? await roots.all())?.isEmpty == true
  }

  private func finish(_ device: OwnDeviceRecord) {
    guard current?.id == device.id else { return }
    current = nil
    try? pending.clear()
    stage.value = .idle
  }

  private func mark(_ device: OwnDeviceRecord, sent: Bool) throws {
    try pending.put(
      PendingLink(
        deviceMark: PendingLink.mark(of: device.id), atMaximum: joinerAtMaximum, sent: sent))
  }

  private func fail(_ device: OwnDeviceRecord) async {
    log.debug("A link made no progress and was undone")
    await undo(device, then: .failed)
  }

  /// Drops the pair of `device` once: its row (and with it the snapshot still queued), its
  /// session and its link DID. A device that answered is removed as the person would remove it:
  /// out of the signed lists, and told to leave until the mediator takes the `unlink`, so one
  /// that has filed the snapshot is not left holding half an account and listed to our contacts. A
  /// pair that was never answered has nothing to be told.
  private func undo(_ device: OwnDeviceRecord, then next: LinkStage) async {
    guard current?.id == device.id else { return }
    current = nil
    let answered = (try? await store.ownDevice(id: device.id))?.name.isEmpty == false
    var outcome = UnlinkOutcome.refused
    if answered { outcome = await unlink(device.id) }
    var removed = outcome == .removed || outcome == .removedUnreached
    if !removed {
      do {
        try await store.deleteOwnDevice(id: device.id)
        removed = true
      } catch {
        log.warning("A link was not undone: \(errorTypeName(error))")
      }
      await transport.retire(ourDid: device.linkOurDid, peerDid: device.linkPeerDid)
    }
    // What a closed database kept is left for the next session to take up
    if removed, (try? pending.get())?.isOf(device.id) == true { try? pending.clear() }
    if current == nil { stage.value = next }
  }

  private func withTimeout<T: Sendable>(
    _ limit: Duration, _ work: @escaping @Sendable () async -> T
  ) async -> T? {
    await withTaskGroup(of: T?.self) { group in
      group.addTask { await work() }
      group.addTask { [sleeper] in
        try? await sleeper.sleep(for: limit)
        return nil
      }
      let first = await group.next() ?? nil
      group.cancelAll()
      return first
    }
  }

  /// Tells the device that showed `code` why it is not linked, over a pair of its own that is
  /// retired once the frame has gone: the device would otherwise wait for the link until its code
  /// lapses. The frame carries the reason and the code's nonce, nothing else. Said once per code,
  /// however often the camera reads it.
  private func tellRefused(_ code: LinkCode, _ reason: LinkRefusal) {
    guard LinkRefusal.told.contains(reason), toldNonce != code.nonce else { return }
    toldNonce = code.nonce
    refusal = Task { [transport, sleeper] in
      guard let ourDid = await transport.mintLinkDid() else { return }
      _ = await Self.within(LinkCodec.acceptTimeout, sleeper) {
        guard await transport.startSession(ourDid: ourDid, peerDid: code.did, keys: code.keys)
        else { return }
        let body = LinkRefusedBody(nonce: code.nonce, reason: reason.wireName)
        _ = await transport.send(
          envelope: LinkRefusedBody.frameOf(body, from: ourDid, to: code.did), ourDid: ourDid,
          peerDid: code.did)
      }
      await transport.retire(ourDid: ourDid, peerDid: code.did)
    }
  }

  private static func within(
    _ limit: Duration, _ sleeper: any Clock<Duration>, _ work: @escaping @Sendable () async -> Void
  ) async -> Bool {
    await withTaskGroup(of: Bool.self) { group in
      group.addTask {
        await work()
        return true
      }
      group.addTask {
        try? await sleeper.sleep(for: limit)
        return false
      }
      let done = await group.next() ?? false
      group.cancelAll()
      return done
    }
  }

  private func rulesAgainst(_ code: LinkCode) async -> LinkRefusal? {
    let own = (try? await store.ownDevices()) ?? []
    return LinkRules.check(
      code: code, accountLevel: await env.level(),
      isMain: (try? await directory.isMain()) ?? false, subscribed: await env.subscribed(),
      linkedPeerDids: own.filter { !$0.main }.map(\.linkPeerDid))
  }
}

/// Makes the link snapshot and queues it, chunk by chunk, for the new device alone.
public struct SnapshotSender: Sendable {
  private let archive: any LinkArchive
  private let contacts: any ContactRowSource
  private let outbox: SyncOutbox

  public init(archive: any LinkArchive, contacts: any ContactRowSource, outbox: SyncOutbox) {
    self.archive = archive
    self.contacts = contacts
    self.outbox = outbox
  }

  /// False when the archive could not be written or queued. `deviceId` is the link nonce, which
  /// keys the archive. `onQueued` runs once all of it is queued and before any of it is sent, which
  /// can take long: from there on it leaves in the next process too.
  public func send(deviceId: String, onQueued: @escaping @Sendable () -> Void) async -> Bool {
    var key = LinkKeys.snapshotKey(nonce: deviceId)
    defer { key.wipeBytes() }
    guard case .success(let data) = await archive.createLink(key: key) else {
      await outbox.endSnapshot(deviceId: deviceId)
      return false
    }
    let chunks = SnapshotChunker.split(id: UUID().uuidString, archive: data)
    return await outbox.queueSnapshot(
      deviceId: deviceId, items: chunks.map { LinkItems.snapshot($0) },
      contact: { await contacts.contactRow(of: $0).map { LinkItems.contact([$0]) } },
      onQueued: onQueued)
  }
}

/// The linked devices of the account on the Linked devices screen: `LinkedDevicesService` over the
/// use cases of the main device.
public struct LinkedDevicesServiceImpl: LinkedDevicesService {
  private let linkUseCase: LinkDeviceUseCase
  private let unlinkUseCase: UnlinkDeviceUseCase
  private let declareUseCase: DeclareLostUseCase
  private let store: DeviceStore
  private let directory: DeviceDirectory
  private let maximum: @Sendable () -> Bool

  public init(
    link: LinkDeviceUseCase, unlink: UnlinkDeviceUseCase, declare: DeclareLostUseCase,
    store: DeviceStore, directory: DeviceDirectory, maximum: @escaping @Sendable () -> Bool
  ) {
    linkUseCase = link
    unlinkUseCase = unlink
    declareUseCase = declare
    self.store = store
    self.directory = directory
    self.maximum = maximum
  }

  public func isMain() async -> Bool { (try? await directory.isMain()) ?? true }

  public func devices() async -> [LinkedDeviceRow] {
    let uncuttable = (try? await store.uncuttableDevices()) ?? []
    return ((try? await store.ownDevices()) ?? []).filter { !$0.main }.map {
      LinkedDeviceRow(
        id: $0.id, name: $0.name, platform: $0.platform, pending: $0.name.isEmpty,
        cannotBeCut: uncuttable.contains($0.id))
    }
  }

  public func isMaximum() async -> Bool { maximum() }

  public func removal() async -> RemovalStatus {
    do {
      return RemovalStatus(
        untold: try await store.removalsOwed(upTo: RemovalTelling.atOnce),
        held: try await store.holdsClosings(at: OwedCloses.heldBack),
        waiting: try await store.removalsOwed(upTo: RemovalTelling.quiet) > 0)
    } catch {
      NyxLog(.chat).warning("What is left of a removal was not read: \(errorTypeName(error))")
      return RemovalStatus()
    }
  }

  public func check(_ text: String) async -> LinkCheck { await linkUseCase.check(text) }

  public func link(_ code: LinkCode) async -> LinkOutcome { await linkUseCase.link(code) }

  public func unlink(_ id: String, lost: Bool) async -> UnlinkOutcome {
    await unlinkUseCase(id, atOnce: lost)
  }

  public func declareLost() async { await declareUseCase() }

  public func linkStage() async -> LinkStage { linkUseCase.stage.value }

  public func cancelLink() async { await linkUseCase.cancel() }

  public func failureShown() async { await linkUseCase.failureShown() }

  public func dropStale() async { await linkUseCase.dropStale() }
}
