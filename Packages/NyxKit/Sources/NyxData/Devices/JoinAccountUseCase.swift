import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxPersistence
import NyxProtocol

/// Makes a DID of its own under each of our roots on a linked device, most recent chat first, and
/// tells the main device the DID, its identity key and the bundles the peers of the root start a
/// session from (`sync device-keys`, navia's `docs/protocol.md`, 7.7). The mediator allows 500 new
/// bindings a day, so one pass makes at most `maxPerPass`; a later pass goes on with the rest.
///
/// At Maximum each DID is a mailbox, and mailboxes made in a burst, or one for every chat of the
/// account, would tie those chats together for the mediator. There only a chat made after the link
/// gets one, on the schedule of the chat moves (`MailboxMigrator`); the chats the link brought get
/// none by themselves.
public struct DeviceMinter: Sendable {
  public static let maxPerPass = 400
  static let chatsAtMaximum = 1

  private let roots: OwnRoots
  private let transport: any DeviceLinkTransport
  private let store: DeviceStore
  private let outbox: SyncOutbox
  private let directory: DeviceDirectory
  private let anonymity: any MaximumAnonymityRepository

  public init(
    roots: OwnRoots, transport: any DeviceLinkTransport, store: DeviceStore, outbox: SyncOutbox,
    directory: DeviceDirectory, anonymity: any MaximumAnonymityRepository
  ) {
    self.anonymity = anonymity
    self.directory = directory
    self.roots = roots
    self.transport = transport
    self.store = store
    self.outbox = outbox
  }

  /// How many of our roots this linked device still makes a DID for; none on the main device.
  public func pending() async throws -> Int {
    guard try await !directory.isMain() else { return 0 }
    return try await waiting().count
  }

  /// The roots with no DID of this device that it makes one for: every one, and at Maximum only
  /// those of the chats made after the link.
  private func waiting() async throws -> [OwnRootChat] {
    let done = Set(try await store.thisDevices().map(\.rootDid))
    let chats = try await roots.all().filter { !done.contains($0.root) }
    guard anonymity.isOn else { return chats }
    let new = Set(try await store.newChats().map(CodeUnitKey.init))
    return chats.filter { new.contains(CodeUnitKey($0.conversationId)) }
  }

  /// The DIDs made the moment chats are filed, by the join or a `contact` item: none at Maximum,
  /// where each is a mailbox and waits for its turn.
  public func mintFiled() async throws {
    guard !anonymity.isOn else { return }
    try await mintAll()
  }

  /// How many roots got a DID in this pass. At Maximum a pass makes one at most: a second mailbox
  /// made right after it would tie the two.
  @discardableResult
  public func mintAll(limit: Int = DeviceMinter.maxPerPass) async throws -> Int {
    var count = 0
    let startedAtMaximum = anonymity.isOn
    let limit = startedAtMaximum ? min(limit, Self.chatsAtMaximum) : limit
    for chat in try await waiting() {
      if count >= limit { break }
      // The level reached Maximum during the pass: what is left waits for its turn, the old chats for
      // good
      if !startedAtMaximum, anonymity.isOn { break }
      guard let did = await transport.mintDeviceDid(conversation: chat.conversationId) else {
        continue
      }
      var bundles: [(peer: String, bundle: PeerBundle)] = []
      for peer in chat.peers {
        if let bundle = await transport.mintBundle(ourDid: did) { bundles.append((peer, bundle)) }
      }
      var identity = bundles.first?.bundle.ik
      if identity == nil { identity = await transport.mintBundle(ourDid: did)?.ik }
      guard let ik = identity else { continue }
      let parts = stride(from: 0, to: bundles.count, by: LinkItems.maxBundles).map {
        Array(bundles[$0..<min($0 + LinkItems.maxBundles, bundles.count)])
      }
      let reports = (parts.isEmpty ? [[]] : parts).map { part in
        DeviceKeys(
          root: chat.root, did: did, ik: ik,
          bundles: part.map {
            DeviceKeyBundle(owner: did, peer: $0.peer, spare: SpareBundle($0.bundle))
          })
      }
      try await outbox.keep(
        DeviceRecord(rootDid: chat.root, deviceDid: did, ik: ik, thisDevice: true),
        reports: reports, madeFor: chat.conversationId)
      count += 1
    }
    return count
  }
}

/// Joins this install to another device's account as a linked device (navia's
/// `docs/protocol.md`, 7.6 and 7.7): the code it shows, the pair the main device makes with it, the
/// snapshot it files, the lists and spares it takes and the DIDs it mints. nyx-android's
/// `JoinAccountUseCase`.
///
/// The device never holds a root key. What the main device sends is filed by the same importer a
/// backup uses, under its own mediator account and privacy level.
public actor JoinAccountUseCase: JoinFlow {
  private let env: any LinkEnvironment
  private let transport: any DeviceLinkTransport
  private let store: DeviceStore
  private let archive: any LinkArchive
  private let minter: DeviceMinter
  private let signer: any ListSigner
  private let ratchet: @Sendable () -> RatchetService
  private let progress: JoinProgress
  private let rootMover: any LinkedRootMover
  private let clock: any NyxClock
  private var assembler = SnapshotAssembler()
  private let log = NyxLog(.chat)

  public init(
    env: any LinkEnvironment, transport: any DeviceLinkTransport, store: DeviceStore,
    archive: any LinkArchive, minter: DeviceMinter, signer: any ListSigner,
    ratchet: @escaping @Sendable () -> RatchetService, progress: JoinProgress,
    rootMover: any LinkedRootMover, clock: any NyxClock = SystemClock()
  ) {
    self.clock = clock
    self.rootMover = rootMover
    self.env = env
    self.transport = transport
    self.store = store
    self.archive = archive
    self.minter = minter
    self.signer = signer
    self.ratchet = ratchet
    self.progress = progress
  }

  /// The code to show, or nil when a link DID could not be made.
  public func showCode() async -> String? {
    await cancel()
    guard let did = await transport.mintLinkDid() else { return nil }
    let nonce = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    // The row says: a pair is waiting on this DID, and the other end is the main device. The main
    // device's DID fills it in
    do {
      try await store.putOwnDevice(
        OwnDeviceRecord(
          id: nonce, name: "", platform: "", main: true, linkOurDid: did, linkPeerDid: ""))
      Diag.event(.deviceLink, (.outcome, 0))
      try await store.markCodeShown(id: nonce, at: clock.currentTimeMillis)
    } catch {
      return nil
    }
    guard await transport.advertiseLink(did),
      let bundle = await transport.mintLinkBundle(ourDid: did)
    else {
      try? await store.deleteOwnDevice(id: nonce)
      return nil
    }
    progress.set(.showingCode)
    return LinkCodec.encode(
      LinkCode(
        did: did, nonce: nonce, level: await env.level(), platform: env.platform(),
        keys: bundle.inviteKeys()))
  }

  /// Gives up the join: nothing of the code is left to answer, and its link DID is let go.
  public func cancel() async {
    assembler.reset()
    for device in ((try? await store.ownDevices()) ?? []) where device.main {
      try? await store.deleteOwnDevice(id: device.id)
      await transport.retire(ourDid: device.linkOurDid, peerDid: device.linkPeerDid)
    }
    progress.set(.idle)
  }

  /// The main device told this device to leave. While the join is still under way that ends the
  /// join as failed, with the PIN kept for the retry, and is true; a joined device leaves.
  public func resetOnUnlink() -> Bool {
    switch progress.step {
    case .paired, .receiving, .importing, .minting, .failed:
      assembler.reset()
      progress.set(.failed)
      return true
    default:
      return false
    }
  }

  /// The main device's `link` reached our link DID `ourDid` from its `from`: the pair is made, and
  /// it is answered.
  public func onLink(ourDid: String, from: String, _ link: NyxProtocol.LinkBody) async {
    try? await store.expireCodes(
      now: clock.currentTimeMillis, validity: LinkCodec.validity.wholeMilliseconds)
    guard let pending = try? await store.pendingJoin(ourLinkDid: ourDid), pending.id == link.nonce
    else {
      log.debug("A link frame with no code waiting dropped")
      return
    }
    var paired = pending
    paired.linkPeerDid = from
    paired.name = link.name
    do {
      try await store.putOwnDevice(paired)
      Diag.event(.deviceLink, (.outcome, 0))
    } catch {
      return
    }
    progress.set(.paired)
    let body = LinkAcceptBody(nonce: link.nonce, name: env.deviceName(), platform: env.platform())
    let sent = await transport.send(
      envelope: LinkAcceptBody.frameOf(body, from: ourDid, to: from), ourDid: ourDid, peerDid: from)
    if sent == .refused { log.warning("The link-accept was refused") }
  }

  /// The main device read the code we show and refused to link us, on our link DID `ourDid`: the
  /// code is spent and the screen says why.
  public func onRefused(ourDid: String, _ refused: LinkRefusedBody) async {
    guard let pending = try? await store.pendingJoin(ourLinkDid: ourDid),
      pending.id == refused.nonce,
      let reason = LinkRefusal(wireName: refused.reason)
    else {
      log.debug("A link-refused with no code waiting dropped")
      return
    }
    assembler.reset()
    try? await store.deleteOwnDevice(id: pending.id)
    await transport.retire(ourDid: pending.linkOurDid, peerDid: "")
    progress.set(.refused(reason))
  }

  /// A chunk of the snapshot came from the main device.
  public func onSnapshot(_ chunk: SnapshotChunk) async {
    guard progress.step != .failed else {
      log.debug("A snapshot chunk after a failed join dropped")
      return
    }
    guard
      let main = ((try? await store.ownDevices()) ?? []).first(where: {
        $0.main && !$0.linkPeerDid.isEmpty
      })
    else {
      log.debug("A snapshot with no pair dropped")
      return
    }
    switch assembler.take(chunk) {
    case .ignored: break
    case .progress: progress.set(.receiving)
    case .complete(let data): await restore(data, from: main)
    }
  }

  private func restore(_ data: Data, from main: OwnDeviceRecord) async {
    progress.set(.importing)
    var key = LinkKeys.snapshotKey(nonce: main.id)
    defer { key.wipeBytes() }
    // The import is stopped when its time is up; one already past its commit still finishes, and
    // that is the join succeeding, however late
    let restored = await withTaskGroup(of: Bool?.self) { [archive, key] group in
      group.addTask {
        if case .success = await archive.restoreLink(data, key: key) { return true }
        return false
      }
      group.addTask {
        try? await Task.sleep(for: LinkCodec.joinImport)
        return nil
      }
      var filed = false
      for await result in group {
        if result == true { filed = true }
        group.cancelAll()
      }
      return filed
    }
    // A cancel or a failure that came while the import ran ends the join here
    guard restored else {
      progress.advance(from: .importing, to: .failed)
      return
    }
    guard progress.advance(from: .importing, to: .minting) else { return }
    do {
      try await minter.mintFiled()
    } catch {
      log.warning("Minting the device DIDs failed: \(errorTypeName(error))")
    }
    progress.advance(from: .minting, to: .done)
  }

  /// The main device's `lists`: the signed lists of our roots, to carry in band, and the spares to
  /// start sessions from. A list that names a DID of this device under another root is that root's
  /// move to a new DID: the device follows it.
  public func onLists(_ lists: OwnLists) async {
    for entry in lists.lists {
      guard let version = ListVersions.of(entry.blob),
        let tag = try? await signer.tag(of: entry.blob)
      else { continue }
      let named = Set(DeviceListBlob.devices(of: entry.blob))
      let ours = (try? await store.thisDevices()) ?? []
      if let old = ours.first(where: { $0.rootDid != entry.root && named.contains($0.deviceDid) })?
        .rootDid
      {
        do {
          try await rootMover.move(old: old, new: entry.root)
        } catch {
          log.warning("A moved root was not followed: \(errorTypeName(error))")
        }
      }
      try? await store.putList(
        DeviceListRecord(
          rootDid: entry.root, own: true, version: Int64(version), tag: tag, blob: entry.blob))
    }
    let thisDevices = (try? await store.thisDevices()) ?? []
    for spare in lists.spares {
      guard let ours = thisDevices.first(where: { $0.rootDid == spare.root })?.deviceDid else {
        continue
      }
      do {
        try await ratchet().startFromSpare(
          ourDid: ours, peerDid: spare.peer, bundle: spare.spare.bundle(ik: spare.ik))
      } catch {
        log.warning("A spare could not start a session: \(errorTypeName(error))")
      }
    }
  }
}
