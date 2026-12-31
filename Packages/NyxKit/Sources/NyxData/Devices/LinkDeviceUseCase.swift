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
    unlink: UnlinkDeviceUseCase, sleeper: any Clock<Duration> = ContinuousClock()
  ) {
    self.unlink = unlink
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
    current = device
    reported = nil
    joinerAtMaximum = code.level == .maximum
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

  /// Ends the link by hand: the snapshot stops, the pair is dropped and the screen is back to its
  /// start.
  public func cancel() async {
    guard let device = current else { return }
    watch?.cancel()
    await undo(device, then: .idle)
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
    guard
      (try? await store.nameOwnDevice(id: device.id, name: name, platform: accept.platform))
        == true
    else { return }
    Diag.event(.deviceLink, (.outcome, 0))
    guard current?.id == device.id else { return }
    if stage.value == .waiting { stage.value = .preparing }
    // The new device may lower no further than this one, so it is told the level. Queued first:
    // the snapshot's send takes it along
    await outbox.settingsChanged(name: nil, level: (await env.level()).backupName)
    guard await snapshots.send(deviceId: device.id) else {
      log.warning("The snapshot of a new device could not be made")
      if let current { await undo(current, then: .failed) }
      return
    }
    if current?.id == device.id && stage.value == .preparing { stage.value = .sending }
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
      switch now {
      case .waiting:
        if quiet >= LinkCodec.acceptTimeout { return await fail(device) }
      case .sending:
        let left = await outbox.owedCount(deviceId: device.id)
        if left == 0 {
          if stage.value == .sending { stage.value = .settling }
        } else if left != owed {
          owed = left
          quiet = .zero
        } else if quiet >= LinkCodec.snapshotStall {
          return await fail(device)
        }
      case .settling:
        if await isReady(device) {
          current = nil
          stage.value = .idle
          return
        }
        if quiet >= LinkCodec.readyTimeout { return await fail(device) }
      default: break
      }
    }
  }

  /// The new device reported its first DID, or there is nothing for it to report: the device is at
  /// Maximum, where DIDs are made slowly and only the latest chat gets one at join, or the account has
  /// no chat.
  private func isReady(_ device: OwnDeviceRecord) async -> Bool {
    if reported == device.id { return true }
    if joinerAtMaximum { return true }
    return ((try? await roots.all()) ?? []).isEmpty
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
    if outcome == .refused {
      try? await store.deleteOwnDevice(id: device.id)
      await transport.retire(ourDid: device.linkOurDid, peerDid: device.linkPeerDid)
    }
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
  private let outbox: SyncOutbox

  public init(archive: any LinkArchive, outbox: SyncOutbox) {
    self.archive = archive
    self.outbox = outbox
  }

  /// False when the archive could not be written. `deviceId` is the link nonce, which keys the
  /// archive.
  public func send(deviceId: String) async -> Bool {
    var key = LinkKeys.snapshotKey(nonce: deviceId)
    defer { key.wipeBytes() }
    guard case .success(let data) = await archive.createLink(key: key) else { return false }
    let chunks = SnapshotChunker.split(id: UUID().uuidString, archive: data)
    await outbox.queueFor(deviceId: deviceId, items: chunks.map { LinkItems.snapshot($0) })
    return true
  }
}

/// The linked devices of the account on the Linked devices screen: `LinkedDevicesService` over the
/// use cases of the main device.
public struct LinkedDevicesServiceImpl: LinkedDevicesService {
  private let linkUseCase: LinkDeviceUseCase
  private let unlinkUseCase: UnlinkDeviceUseCase
  private let store: DeviceStore
  private let directory: DeviceDirectory

  public init(
    link: LinkDeviceUseCase, unlink: UnlinkDeviceUseCase, store: DeviceStore,
    directory: DeviceDirectory
  ) {
    linkUseCase = link
    unlinkUseCase = unlink
    self.store = store
    self.directory = directory
  }

  public func isMain() async -> Bool { (try? await directory.isMain()) ?? true }

  public func devices() async -> [LinkedDeviceRow] {
    ((try? await store.ownDevices()) ?? []).filter { !$0.main }.map {
      LinkedDeviceRow(id: $0.id, name: $0.name, platform: $0.platform, pending: $0.name.isEmpty)
    }
  }

  public func check(_ text: String) async -> LinkCheck { await linkUseCase.check(text) }

  public func link(_ code: LinkCode) async -> LinkOutcome { await linkUseCase.link(code) }

  public func unlink(_ id: String) async -> UnlinkOutcome { await unlinkUseCase(id) }

  public func linkStage() async -> LinkStage { linkUseCase.stage.value }

  public func cancelLink() async { await linkUseCase.cancel() }

  public func failureShown() async { await linkUseCase.failureShown() }

  public func dropStale() async { await linkUseCase.dropStale() }
}
