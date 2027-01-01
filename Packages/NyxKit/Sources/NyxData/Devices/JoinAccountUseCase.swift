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
/// none by themselves. A device whose link pair is no mailbox, as one linked below Maximum and
/// raised later, makes none there: its pair is on the main connection, and a mailbox made beside it
/// would be tied to the account.
///
/// Each DID is reported with its closing (`Closer`), without which the main device cannot cut it
/// off.
public struct DeviceMinter: Sendable {
  public static let maxPerPass = 400
  static let chatsAtMaximum = 1
  /// How many DIDs of this device are advertised as soon as they are kept, so their chats can be
  /// called while the rest are made. The mediator counts a new DID and its call verifier alike
  /// against the 500 changes of an account's day, and a chat without a DID gets no messages.
  static let callableAtOnce = 40

  private let roots: OwnRoots
  private let transport: any DeviceLinkTransport
  private let store: DeviceStore
  private let outbox: SyncOutbox
  private let directory: DeviceDirectory
  private let closer: any Closer
  /// Read before each DID: the level can reach Maximum while a pass runs.
  private let anonymity: any MaximumAnonymityRepository
  /// Whether the person or the main device has chosen a level: until then none is below Maximum.
  private let levelChosen: @Sendable () -> Bool
  /// Whether a DID of ours is a mailbox. It throws where that cannot be read.
  private let isMailbox: @Sendable (_ ourDid: String) async throws -> Bool
  /// One pass at a time: two would each make a DID for the same root.
  private let pass = AsyncLock()

  public init(
    roots: OwnRoots, transport: any DeviceLinkTransport, store: DeviceStore, outbox: SyncOutbox,
    directory: DeviceDirectory, closer: any Closer, anonymity: any MaximumAnonymityRepository,
    levelChosen: @escaping @Sendable () -> Bool,
    isMailbox: @escaping @Sendable (String) async throws -> Bool
  ) {
    self.anonymity = anonymity
    self.levelChosen = levelChosen
    self.isMailbox = isMailbox
    self.directory = directory
    self.closer = closer
    self.roots = roots
    self.transport = transport
    self.store = store
    self.outbox = outbox
  }

  private var atMaximum: Bool { anonymity.isOn || !levelChosen() }

  /// How many of our roots this linked device still makes a DID for; none on the main device.
  public func pending() async throws -> Int {
    guard try await !directory.isMain() else { return 0 }
    return try await waiting().count
  }

  /// The roots with no DID of this device that it makes one for: every one, and at Maximum only
  /// those of the chats made after the link, none where the link pair is no mailbox.
  private func waiting() async throws -> [OwnRootChat] {
    let done = Set(try await store.thisDevices().map(\.rootDid))
    let chats = try await roots.all().filter { !done.contains($0.root) }
    guard atMaximum else { return chats }
    guard let main = try await store.ownDevices().first(where: \.main),
      try await isMailbox(main.linkOurDid)
    else { return [] }
    let new = Set(try await store.newChats().map(CodeUnitKey.init))
    return chats.filter { new.contains(CodeUnitKey($0.conversationId)) }
  }

  /// The DIDs made the moment chats are filed, by the join or a `contact` item: none at Maximum,
  /// where each is a mailbox and waits for its turn.
  public func mintFiled() async throws {
    guard !atMaximum else { return }
    try await mintAll()
  }

  /// How many roots got a DID in this pass. At Maximum a pass makes one at most: a second mailbox
  /// made right after it would tie the two.
  @discardableResult
  public func mintAll(limit: Int = DeviceMinter.maxPerPass) async throws -> Int {
    try await pass.withLock { try await mint(limit: limit) }
  }

  private func mint(limit: Int) async throws -> Int {
    var count = 0
    let made = try await store.thisDevices().count
    var later: [String] = []
    // After the last mint, also of a pass cut short. A pass that stopped at its limit has chats
    // left to mint for, and the mints come first: the next connect advertises these
    defer { if !later.isEmpty, count < limit { transport.deviceDidsKept(later) } }
    let startedAtMaximum = atMaximum
    for chat in try await waiting() {
      if count >= (atMaximum ? min(limit, Self.chatsAtMaximum) : limit) { break }
      // The level reached Maximum during the pass: what is left waits for its turn, the old chats for
      // good
      if !startedAtMaximum, atMaximum { break }
      guard let did = await transport.mintDeviceDid(conversation: chat.conversationId) else {
        continue
      }
      guard try await report(chat, did: did, asked: false) else { continue }
      if made + count < Self.callableAtOnce {
        transport.deviceDidsKept([did])
      } else {
        later.append(did)
      }
      count += 1
    }
    return count
  }

  /// The person asked for the chat `conversationId`: this device's DID there is made now where it
  /// has none, and reported anew where the main device's list does not name it. Its report keeps no
  /// time, and only this chat's is released. `noted` runs once the DID stands and before anything
  /// is sent. False when there was no DID to be had.
  public func ask(
    _ conversationId: String, noted: @Sendable (_ did: String) async throws -> Void
  ) async throws -> Bool {
    let asked = try await pass.withLock { () async throws -> (did: String, owed: Bool)? in
      // Not `all()`, which leaves the hidden chats out: this one was opened and asked for
      guard try await !directory.isMain(),
        let root = try await roots.rootOfConversation(conversationId),
        let chat = try await roots.of(root)
      else { return nil }
      var did = try await store.thisDevices().first {
        $0.rootDid.utf8.elementsEqual(chat.root.utf8)
      }?.deviceDid
      // One made below Maximum is no mailbox: at Maximum it is neither told of nor used again
      if atMaximum, let old = did, !(try await isMailbox(old)) {
        try await outbox.forgetReports(old)
        try await store.forgetThisDevice(old)
        await transport.discardDeviceDid(old)
        did = nil
      }
      if did == nil { did = await transport.mintDeviceDid(conversation: conversationId) }
      guard let did else { return nil }
      let owed = try await !store.isNamedHere(root: chat.root)
      // One that was reported and has no answer is reported again
      if owed, try await !outbox.releaseReports(did),
        try await !report(chat, did: did, asked: true)
      {
        return nil
      }
      return (did, owed)
    }
    guard let asked else { return false }
    try await noted(asked.did)
    if asked.owed { await outbox.sendAsked() }
    return true
  }

  /// Closes the mailboxes of this linked device that none of its rows names: one whose ask or pass
  /// was cut off after it was made, or one dropped and not closed. Between two passes, so a mailbox
  /// being made is none of them.
  public func closeUnnamed() async throws {
    try await pass.withLock {
      guard try await !directory.isMain() else { return }
      for did in try await store.unnamedChatMailboxes() {
        await transport.discardDeviceDid(did)
      }
    }
  }

  /// Keeps `did` as this device's under the root of `chat`, in one write with the report that tells
  /// the main device of it, with the bundles the peers there start a session from. False when no
  /// bundle or no closing could be made.
  private func report(_ chat: OwnRootChat, did: String, asked: Bool) async throws -> Bool {
    var bundles: [(peer: String, bundle: PeerBundle)] = []
    for peer in chat.peers {
      if let bundle = await transport.mintBundle(ourDid: did) { bundles.append((peer, bundle)) }
    }
    var identity = bundles.first?.bundle.ik
    if identity == nil { identity = await transport.mintBundle(ourDid: did)?.ik }
    guard let ik = identity else { return false }
    // A main device that cuts this one off lists no DID without its closing: one that was not
    // signed is made again later
    guard let close = try await closer.sign(did) else { return false }
    let parts = stride(from: 0, to: bundles.count, by: LinkItems.maxBundles).map {
      Array(bundles[$0..<min($0 + LinkItems.maxBundles, bundles.count)])
    }
    let mailbox = try await isMailbox(did)
    let reports = (parts.isEmpty ? [[]] : parts).map { part in
      DeviceKeys(
        root: chat.root, did: did, ik: ik, mailbox: mailbox,
        bundles: part.map {
          DeviceKeyBundle(owner: did, peer: $0.peer, spare: SpareBundle($0.bundle))
        }, close: close)
    }
    try await outbox.keep(
      DeviceRecord(rootDid: chat.root, deviceDid: did, ik: ik, thisDevice: true),
      reports: reports, madeFor: chat.conversationId, asked: asked)
    return true
  }
}

/// Joins this install to another device's account as a linked device (navia's
/// `docs/protocol.md`, 7.6 and 7.7): the code it shows, the pair the main device makes with it, the
/// snapshot it files, the lists and spares it takes and the DIDs it mints. nyx-android's
/// `JoinAccountUseCase`.
///
/// The device never holds a root key. What the main device sends is filed by the same importer a
/// backup uses, under its own mediator account and privacy level.
///
/// A join ends whole or not at all. It is complete when the main device has this device on its
/// lists (`JoinConfirmation`), and only then does the mark of a pending join go (`JoinMarker`).
/// Whatever ends it before that starts it over: from a new code while nothing was filed, with the
/// PIN kept, and otherwise from Welcome, after this install erased itself (`UnfinishedJoin`).
public actor JoinAccountUseCase: JoinFlow {
  /// How long a cancel waits for the main device to be told.
  static let tellLimit: Duration = .seconds(5)
  static let markRetry: Duration = .seconds(5)

  private let firstWrites: FirstWriteWait
  private let env: any LinkEnvironment
  private let transport: any DeviceLinkTransport
  private let store: DeviceStore
  private let archive: any LinkArchive
  private let minter: DeviceMinter
  private let signer: any ListSigner
  private let ratchet: @Sendable () -> RatchetService
  private let progress: JoinProgress
  private let rootMover: any LinkedRootMover
  private let marker: any JoinMarker
  private let confirmation: JoinConfirmation
  private let unfinished: UnfinishedJoin
  private let clock: any NyxClock
  private let sleeper: any Clock<Duration>
  private var assembler = SnapshotAssembler()
  /// A code is made, claimed or given up, and the last chunk taken as far as the mark that the
  /// account is being filed, by one caller at a time: each decides by the mark and the pair, and
  /// none may act on what another is about to change.
  private let turn = AsyncLock()
  /// When the code on show was made. Nil after a restart: a code the screen no longer shows has
  /// lapsed.
  private var codeShownAt: Int64?
  /// The import and what follows it. It outlives the frame that brought the last chunk.
  private var filing: Task<Void, Never>?
  private var undoing: Task<Void, Never>?
  /// The main device removed this one while an undo was under way.
  private var unlinked = false
  private let log = NyxLog(.chat)

  public init(
    env: any LinkEnvironment, transport: any DeviceLinkTransport, store: DeviceStore,
    archive: any LinkArchive, minter: DeviceMinter, signer: any ListSigner,
    ratchet: @escaping @Sendable () -> RatchetService, progress: JoinProgress,
    rootMover: any LinkedRootMover, marker: any JoinMarker, confirmation: JoinConfirmation,
    unfinished: UnfinishedJoin, firstWrites: FirstWriteWait, clock: any NyxClock = SystemClock(),
    sleeper: any Clock<Duration> = ContinuousClock()
  ) {
    self.firstWrites = firstWrites
    self.clock = clock
    self.sleeper = sleeper
    self.rootMover = rootMover
    self.marker = marker
    self.confirmation = confirmation
    self.unfinished = unfinished
    self.env = env
    self.transport = transport
    self.store = store
    self.archive = archive
    self.minter = minter
    self.signer = signer
    self.ratchet = ratchet
    self.progress = progress
  }

  /// The code to show, or nil when a link DID could not be made or a join that filed the account
  /// has to be undone first.
  public func showCode() async -> String? {
    do {
      return try await turn.withLock { try await newCode() }
    } catch {
      log.warning("No link code was made: \(errorTypeName(error))")
      return nil
    }
  }

  private func newCode() async throws -> String? {
    if try await isLinked() { return nil }
    if try marker.stage() == .filed {
      startOver()
      return nil
    }
    try await drop()
    Task { [unfinished] in await unfinished.tellLeft() }
    try marker.mark(.code)
    await confirmation.reset()
    guard let did = await transport.mintLinkDid() else { return nil }
    let nonce = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    // The row says: a pair is waiting on this DID, and the other end is the main device. The main
    // device's DID fills it in
    try await store.putOwnDevice(
      OwnDeviceRecord(
        id: nonce, name: "", platform: "", main: true, linkOurDid: did, linkPeerDid: ""))
    Diag.event(.deviceLink, (.outcome, 0))
    let now = clock.currentTimeMillis
    try await store.markCodeShown(id: nonce, at: now)
    guard await transport.advertiseLink(did),
      let bundle = await transport.mintLinkBundle(ourDid: did)
    else {
      try? await store.deleteOwnDevice(id: nonce)
      return nil
    }
    codeShownAt = now
    progress.set(.showingCode)
    return LinkCodec.encode(
      LinkCode(
        did: did, nonce: nonce, level: await env.level(), platform: env.platform(),
        keys: bundle.inviteKeys()))
  }

  /// Whether the snapshot of the account is still to come. It holds every chat the main device
  /// had when it was made.
  public func awaitsSnapshot() throws -> Bool {
    let stage = try marker.stage()
    return stage == .code || stage == .paired
  }

  /// Gives up the join: nothing of the code is left to answer, and its link DID is let go.
  public func cancel() async {
    do {
      try await turn.withLock { try await giveUp() }
    } catch {
      log.warning("The join was not cancelled cleanly: \(errorTypeName(error))")
    }
  }

  private func giveUp() async throws {
    if try await isLinked() { return }
    if try marker.stage() == .filed { return startOver() }
    try await drop()
    // The keys of the pair go with the session the caller closes now
    _ = await bounded(Self.tellLimit, on: sleeper) { [unfinished] in
      await unfinished.tellLeft()
      return true
    }
    try marker.clear()
  }

  /// Whether a join is complete here: its pair is the account's, and neither a code nor a cancel
  /// may touch it.
  private func isLinked() async throws -> Bool {
    if try marker.stage() != nil { return false }
    return try await store.ownDevices().contains { $0.main && !$0.linkPeerDid.isEmpty }
  }

  private func drop() async throws {
    assembler.reset()
    codeShownAt = nil
    try await unfinished.dropPair()
    progress.set(.idle)
  }

  /// After a login: whether a join is still to be finished or undone here. A mark whose join is
  /// complete, or that is none of this install's, goes instead: it must neither keep an account
  /// from its chats nor have it erased. What cannot be read leaves it pending.
  public func isPending() async -> Bool {
    do {
      return try await turn.withLock {
        guard let stage = try marker.stage() else { return false }
        if progress.step.arriving { return true }
        if try await unfinished.isUnderWay(stage) { return true }
        try marker.finish()
        progress.settle()
        return false
      }
    } catch {
      log.warning("Whether a join is under way was not read: \(errorTypeName(error))")
      return true
    }
  }

  /// A graph built while the mark could not be read holds a join under way (`JoinProgress`), and
  /// with it the lock's close of the session: it ends here once the mark reads as absent.
  public func settleUnread() {
    guard undoing == nil, progress.step == .startingOver else { return }
    do {
      if try marker.stage() == nil { progress.settle() }
    } catch {
      log.warning("The mark of a join was not read: \(errorTypeName(error))")
    }
  }

  /// An `unlink` came before the join was done: the main device undid the link, so the join starts
  /// over and no account is deleted. False when the join was done or never ran here, and the unlink
  /// is a real one.
  public func resetBeforeDone() throws -> Bool {
    switch try marker.stage() {
    case nil:
      return false
    case .filed:
      // Taken for the undo, which runs from here: one that finds the join complete after all leaves
      // the account then
      unlinked = true
      startOver(tell: false)
    case .code, .paired:
      assembler.reset()
      progress.fail()
    }
    return true
  }

  /// The main device's `link` reached our link DID `ourDid` from its `from`: the pair is made, and
  /// it is answered.
  public func onLink(ourDid: String, from: String, _ link: NyxProtocol.LinkBody) async {
    let claimed = try? await turn.withLock { await claim(ourDid: ourDid, from: from, link) }
    guard claimed == true else { return }
    let body = LinkAcceptBody(
      nonce: link.nonce, name: env.deviceName(), platform: env.platform(), closings: true)
    let sent = await transport.send(
      envelope: LinkAcceptBody.frameOf(body, from: ourDid, to: from), ourDid: ourDid, peerDid: from)
    if sent == .refused { log.warning("The link-accept was refused") }
  }

  private func claim(ourDid: String, from: String, _ link: NyxProtocol.LinkBody) async -> Bool {
    try? await store.expireCodes(
      now: clock.currentTimeMillis, validity: LinkCodec.validity.wholeMilliseconds)
    guard let pending = try? await store.pendingJoin(ourLinkDid: ourDid), pending.id == link.nonce
    else {
      log.debug("A link frame with no code waiting dropped")
      return false
    }
    // The code is good for `LinkCodec.validity`: after that nobody who saw it can claim the join
    guard let shown = codeShownAt,
      clock.currentTimeMillis - shown <= LinkCodec.validity.wholeMilliseconds
    else {
      try? await drop()
      log.debug("A link frame for a lapsed code dropped")
      return false
    }
    var paired = pending
    paired.linkPeerDid = from
    paired.name = link.name
    do {
      try marker.mark(.paired)
      try await store.putOwnDevice(paired)
      Diag.event(.deviceLink, (.outcome, 0))
    } catch {
      log.warning("A pair was not kept: \(errorTypeName(error))")
      try? await drop()
      return false
    }
    progress.set(.paired)
    return true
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
    codeShownAt = nil
    try? await store.deleteOwnDevice(id: pending.id)
    await transport.retire(ourDid: pending.linkOurDid, peerDid: "")
    progress.set(.refused(reason))
  }

  /// A chunk of the snapshot came from the main device. With the last one this returns once the
  /// account is filed: the items behind it belong to its rows.
  public func onSnapshot(_ chunk: SnapshotChunk) async {
    let filed = try? await turn.withLock { await take(chunk) }
    _ = await filed?.value
  }

  private func take(_ chunk: SnapshotChunk) async -> Task<Bool, Never>? {
    progress.failIfStalled()
    let now = progress.step
    guard now == .paired || now == .receiving,
      let main = ((try? await store.ownDevices()) ?? []).first(where: {
        $0.main && !$0.linkPeerDid.isEmpty
      })
    else {
      log.debug("A snapshot chunk no join waits for dropped")
      return nil
    }
    switch assembler.take(chunk) {
    case .ignored: break
    case .progress: progress.set(.receiving)
    case .complete(let data): return file(data, from: main)
    }
    return nil
  }

  /// Files the snapshot in a task of its own, since what follows needs the items behind it. The
  /// task it returns ends once the account is filed, or is not to be.
  private func file(_ data: Data, from main: OwnDeviceRecord) -> Task<Bool, Never>? {
    guard progress.set(.importing) else { return nil }
    do {
      try marker.mark(.filed)
    } catch {
      log.warning("The mark of a join was not written: \(errorTypeName(error))")
      progress.fail(.noSpace)
      return nil
    }
    let imported = Task { await importSnapshot(data, from: main) }
    filing = Task {
      let filed = await withTaskCancellationHandler {
        await imported.value
      } onCancel: {
        imported.cancel()
      }
      if filed, !Task.isCancelled { await confirm() }
    }
    return imported
  }

  /// False when nothing of the snapshot is here. The join has then failed, or is being undone
  /// where something may be left.
  private func importSnapshot(_ data: Data, from main: OwnDeviceRecord) async -> Bool {
    var key = LinkKeys.snapshotKey(nonce: main.id)
    defer { key.wipeBytes() }
    // The import is stopped when its time is up; one already past its commit still finishes, and
    // that is the join succeeding, however late
    let result = await bounded(LinkCodec.joinImport, on: sleeper) { [archive, key] in
      await archive.restoreLink(data, key: key)
    }
    if case .success = result { return true }
    let problem: JoinProblem? =
      switch result {
      case .failed(.newerSchema): .outdated
      case .failed(.noSpace): .noSpace
      default: nil
      }
    do {
      if try await unfinished.isUntouched() {
        try marker.mark(.paired)
        progress.fail(problem)
        return false
      }
    } catch {
      log.warning("What a failed import left was not read: \(errorTypeName(error))")
    }
    startOver(problem: problem)
    return false
  }

  /// The join is complete once the main device has this device on its lists and the mark is off
  /// the disk. The DIDs that are not made by then follow while the app is open already.
  private func confirm() async {
    // At Maximum the join makes no DID: nothing is being prepared, and nothing is waited for
    if await env.level() != .maximum {
      guard progress.advance(from: .importing, to: .minting) else { return }
    }
    var complete = await confirmation.wait()
    if Task.isCancelled { return }
    if complete { complete = await finishMark() }
    if Task.isCancelled { return }
    if complete {
      progress.set(.done)
    } else {
      startOver()
    }
  }

  private func finishMark() async -> Bool {
    var waited = Duration.zero
    while waited < LinkCodec.joinConfirm {
      do {
        try marker.finish()
        return true
      } catch {
        log.warning("The mark of a join did not go: \(errorTypeName(error))")
      }
      guard (try? await sleeper.sleep(for: Self.markRetry)) != nil else { break }
      waited += Self.markRetry
    }
    return false
  }

  /// Undoes a join that filed the account, once: this install erases itself and starts again.
  private func startOver(tell: Bool = true, problem: JoinProblem? = nil) {
    progress.set(.startingOver)
    guard undoing == nil else { return }
    undoing = Task { await undo(tell: tell, problem: problem) }
  }

  private func undo(tell: Bool, problem: JoinProblem?) async {
    // Also after an erase: the next account's join is undone on this use case too
    defer {
      undoing = nil
      unlinked = false
    }
    filing?.cancel()
    await filing?.value
    await confirmation.stop()
    do {
      if try await unfinished.erase(tell: tell, problem: problem) {
        // Nothing is left to hold a session open for
        progress.set(.idle)
      } else {
        progress.settle()
        if unlinked { await unfinished.leave() }
      }
    } catch {
      // Cancelled: the mark stays for the next look
    }
  }

  /// The erase of the phone: the graph lives on and serves the next account, so what is held here
  /// of the one that is going is forgotten. An undo that runs erased the phone itself and ends by
  /// its own hand.
  public func forget() async {
    assembler.reset()
    codeShownAt = nil
    guard undoing == nil else { return }
    filing?.cancel()
    filing = nil
    progress.set(.idle)
    await confirmation.reset()
  }

  /// Mints the DIDs of the roots this linked device has none under yet; the main device has
  /// nothing to mint.
  public func mintNew() async {
    do {
      guard try await store.ownDevices().contains(where: \.main) else { return }
      try await minter.mintFiled()
    } catch {
      log.warning("Minting the device DIDs failed: \(errorTypeName(error))")
    }
  }

  /// The DIDs the stored lists of `roots` name.
  private func listed(under roots: [String?]) async -> Set<String> {
    var dids = Set<String>()
    for root in roots.compactMap({ $0 }) {
      if let list = try? await store.list(root: root), list.own {
        dids.formUnion(DeviceListBlob.devices(of: list.blob))
      }
    }
    return dids
  }

  /// The main device's `lists`: the signed lists of our roots, to carry in band, and the spares to
  /// start sessions from. A list that names a DID of this device under another root is that root's
  /// move to a new DID: the device follows it.
  public func onLists(_ lists: OwnLists) async {
    await confirmation.onLists()
    for entry in lists.lists {
      guard let version = ListVersions.of(entry.blob),
        let tag = try? await signer.tag(of: entry.blob)
      else { continue }
      let named = Set(DeviceListBlob.devices(of: entry.blob))
      let ours = (try? await store.thisDevices()) ?? []
      let old = ours.first(where: { $0.rootDid != entry.root && named.contains($0.deviceDid) })?
        .rootDid
      // Read before the move ends the list of the old root
      let before = await listed(under: [entry.root, old])
      if let old {
        do {
          try await rootMover.move(old: old, new: entry.root)
        } catch {
          log.warning("A moved root was not followed: \(errorTypeName(error))")
        }
      }
      // A newer list that no longer names this device's DID: the chat moved on without it, and
      // can be set up again
      do {
        if let dropped = try await store.forgetDroppedDid(
          root: entry.root, version: Int64(version), blob: entry.blob)
        {
          await transport.discardDeviceDid(dropped)
        }
      } catch {
        log.warning("A dropped DID was not forgotten: \(errorTypeName(error))")
        continue
      }
      let fresh = ((try? await store.thisDevices()) ?? []).filter {
        $0.rootDid == entry.root && named.contains($0.deviceDid) && !before.contains($0.deviceDid)
      }
      do {
        // Held before the list is stored, so its chat never shows as set up in between
        try await firstWrites.begin(fresh.map(\.deviceDid))
      } catch {
        log.warning("The wait of a new mailbox was not kept: \(errorTypeName(error))")
        continue
      }
      try? await store.putList(
        DeviceListRecord(
          rootDid: entry.root, own: true, version: Int64(version), tag: tag, blob: entry.blob))
      let mine = (try? await store.thisDevices()) ?? []
      if mine.contains(where: { $0.rootDid == entry.root && named.contains($0.deviceDid) }) {
        await confirmation.onNamed()
      }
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
