import NyxFoundation

/// What the account delete needs from the main mediator socket: nyx-android's `AccountCloseChannel`.
public protocol AccountCloseChannel: Sendable {
  /// Brings the main socket up and waits for it to authenticate; false when it does not in time.
  func connect() async -> Bool

  /// Sends one `account-close` page and waits for the mediator's ACK; false for a NACK, a timeout
  /// or no connection.
  func sendPage(_ dids: [String], last: Bool) async -> Bool

  /// Marks that the mediator ends this connection after the `last` page, so no reconnect and no
  /// readvertise pass follows and rebuilds the account. `false` takes the mark back when the page
  /// failed, and redials.
  func expectClose(_ expected: Bool)

  /// Stops every advertise on this phone while the delete runs, so none binds a DID again after
  /// its page was ACKed; `false` lets them go on again, for a delete that failed.
  func stopAdvertising(_ stopped: Bool)
}

/// Deletes the account: the mediator first, then this phone. The port of nyx-android's
/// `DeleteAccountUseCase`.
///
/// The mediator is told the receive DIDs in pages of `pageSize` (`account-close`; the mediator
/// keeps no list of an account's DIDs, so the phone names them): the DIDs of the unexpired
/// invites, of the direct conversations and of the groups, once each, none of a mailbox. The `last`
/// page also ends the account's queue, registrations and slots, and the mediator then ends the
/// socket. The close is marked as expected BEFORE that page goes out, and advertising stops before
/// the first page, so no reconnect or readvertise pass can bind a DID again behind a page. A page is sent up to `tries` times under a
/// fresh id, each try after the first on a socket brought up again.
///
/// On the main device of an account with linked devices, `sync account-delete` goes to each of them
/// first (`AccountDeleteNotice`); a device that is offline runs it when it next connects. The device
/// DIDs and the link DIDs of this install are named to the mediator with the rest
/// (`MediatorRoutingRepository.conversationReceiveDids()`).
///
/// The phone is wiped (`retire`, with no note for Welcome) only after the `last` page was ACKed, or
/// on `eraseOnly()`. Maximum-level mailboxes and whistle accounts are not closed, as that would tie
/// them to the account: they expire on the mediator by themselves. Peers are not told, and no
/// marker of the delete is kept anywhere.
///
/// It runs in a task of its own, so a lock, a screen closing or a cancelled caller cannot cancel it
/// half way.
public struct DeleteAccountUseCase: Sendable {
  public enum Outcome: Sendable, Equatable {
    case deleted
    case failed
    /// The mediator deleted the account but this phone could not be wiped: only `eraseOnly()` is
    /// left.
    case wipeFailed
  }

  public static let pageSize = 64
  public static let tries = 3

  private let inviteRepository: any InviteRepository
  private let mediatorRoutingRepository: any MediatorRoutingRepository
  private let mailboxRegistry: any MailboxRegistry
  private let channel: any AccountCloseChannel
  private let retire: @Sendable () async throws -> Void
  private let otherDevices: (any AccountDeleteNotice)?
  private let log: NyxLog

  /// `retire` erases this phone and opens Welcome, leaving no note (`RetireDeviceUseCase`).
  public init(
    inviteRepository: any InviteRepository,
    mediatorRoutingRepository: any MediatorRoutingRepository,
    mailboxRegistry: any MailboxRegistry,
    channel: any AccountCloseChannel,
    otherDevices: (any AccountDeleteNotice)? = nil,
    retire: @escaping @Sendable () async throws -> Void
  ) {
    self.init(
      inviteRepository: inviteRepository, mediatorRoutingRepository: mediatorRoutingRepository,
      mailboxRegistry: mailboxRegistry, channel: channel, otherDevices: otherDevices,
      retire: retire, log: NyxLog(.websocket))
  }

  init(
    inviteRepository: any InviteRepository,
    mediatorRoutingRepository: any MediatorRoutingRepository,
    mailboxRegistry: any MailboxRegistry,
    channel: any AccountCloseChannel,
    otherDevices: (any AccountDeleteNotice)? = nil,
    retire: @escaping @Sendable () async throws -> Void,
    log: NyxLog
  ) {
    self.inviteRepository = inviteRepository
    self.mediatorRoutingRepository = mediatorRoutingRepository
    self.mailboxRegistry = mailboxRegistry
    self.channel = channel
    self.retire = retire
    self.otherDevices = otherDevices
    self.log = log
  }

  /// The delete. On `.failed` nothing was wiped and the caller may run it again or `eraseOnly()`.
  ///
  public func callAsFunction() async -> Outcome {
    let running = Task { await run() }
    return await running.value
  }

  /// Wipes this phone with no call to the mediator, for a person who cannot or will not reach it.
  public func eraseOnly() async throws {
    let erasing = Task { try await retire() }
    try await erasing.value
  }

  private func run() async -> Outcome {
    // No advertise may bind a DID again once its page was ACKed, so none goes out from here on,
    // the connect's own pass included
    channel.stopAdvertising(true)
    let outcome = await close()
    if outcome == .failed { channel.stopAdvertising(false) }
    return outcome
  }

  private func close() async -> Outcome {
    let pages: [[String]]
    do {
      // Read before the connect: its readvertise pass sweeps expired invites, and a swept record
      // names no DID any more
      let dids = try await receiveDids()
      guard await channel.connect() else { return .failed }
      // The other devices of the account close their own accounts too: they are told before this
      // one's goes
      await otherDevices?.send()
      pages = Self.pages(of: dids)
    } catch {
      log.warning("Receive DIDs not read: \(errorTypeName(error))")
      return .failed
    }
    for page in pages.dropLast() {
      if await !send(page, last: false) { return .failed }
    }
    guard await send(pages[pages.count - 1], last: true) else { return .failed }
    do {
      try await retire()
      return .deleted
    } catch {
      // The account is gone from the mediator: only this phone is left to erase
      log.warning("Wipe failed after the delete: \(errorTypeName(error))")
      return .wipeFailed
    }
  }

  /// The DIDs of the sources, deduped in order, with the blank and the mailbox ones out: the live
  /// invites, the conversations and groups, and the two that can still be bound with no row to
  /// receive on: a PENDING direct row that aged out and an expired invite not yet swept. The
  /// mediator skips a DID that is not bound to this account.
  private func receiveDids() async throws -> [String] {
    var listed = Set(try await mailboxRegistry.mailboxDids().map(CodeUnitKey.init))
    var dids: [String] = []
    let sources = [
      try await inviteRepository.pendingInviteDidsOrThrow(),
      try await mediatorRoutingRepository.conversationReceiveDids(),
      try await mediatorRoutingRepository.agedOutPendingDids(),
      try await inviteRepository.expiredInviteDidsOrThrow(),
    ]
    for did in sources.joined() where !did.isBlank && listed.insert(CodeUnitKey(did)).inserted {
      dids.append(did)
    }
    return dids
  }

  /// At least one page: with no DIDs the `last` page goes alone.
  static func pages(of dids: [String]) -> [[String]] {
    if dids.isEmpty { return [[]] }
    return stride(from: 0, to: dids.count, by: pageSize).map {
      Array(dids[$0..<min($0 + pageSize, dids.count)])
    }
  }

  /// Sends a page up to `tries` times. A try that failed may have lost the socket, so the next one
  /// brings it up again first. The close is expected only while the `last` page is out: a lost
  /// `last` page takes the mark back so the socket can come up again for the next try.
  private func send(_ dids: [String], last: Bool) async -> Bool {
    for attempt in 0..<Self.tries {
      if attempt > 0, await !channel.connect() { return false }
      if last { channel.expectClose(true) }
      if await channel.sendPage(dids, last: last) { return true }
      if last { channel.expectClose(false) }
    }
    return false
  }
}
