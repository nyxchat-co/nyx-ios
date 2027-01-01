import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol

/// Closes the DIDs of a removed device at the mediator with the closings the device signed (navia's
/// `docs/protocol.md`, 7.6, "Removing a device"): nyx-android's `OwedCloses`.
///
/// At Maximum each closing goes only on the socket that already forwards to its DID: on the main
/// connection, or on a mailbox's own link, and the ones on a mailbox only when the person chose to
/// cut at once. That choice is stored with the device. Without it a closing on a mailbox is held,
/// and a level that was lower for a while changes nothing of what is still held. Below Maximum
/// every closing is owed, and that of a link pair that is a mailbox goes on the main connection, as
/// the pair never leaves its mailbox. The account DID goes
/// after every other owed DID of its device that can go, and never alone; at Maximum only for a
/// device that has one of those on the main connection already. A closing the mediator
/// answered with `ok` or `invalid` is kept and presented again about a week later: a mediator
/// restored from an older copy would have forgotten it, and `invalid` is also what a DID it could
/// not resolve gets.
public actor OwedCloses: UnlinkRetry {
  /// Marks a closing of a removed device that has no time yet: it is due below Maximum only.
  static let heldBack = Int64.max
  private static let day: Int64 = 24 * 60 * 60 * 1000
  public static let againAfter: Range<Int64> = (5 * day)..<(9 * day)
  private static let rateLimitedSeconds: Int64 = 3600
  private static let unavailableSeconds: Int64 = 60

  private let closings: ClosingStore
  private let wire: any DidCloser
  private let isMailbox: @Sendable (String) async throws -> Bool
  private let isClosed: @Sendable (String) async throws -> Bool
  private let maximum: @Sendable () -> Bool
  private let ask: @Sendable () async throws -> Void
  private let again: @Sendable () -> Int64
  private let clock: any NyxClock
  private let lock = AsyncLock()
  private var batch = LinkItems.maxClosings
  private var unavailable = false
  /// When a held row that the mediator did not take may go again below Maximum. In memory only: a
  /// process that ended tries it again at once.
  private var notBefore: [CodeUnitKey: Int64] = [:]
  private let log = NyxLog(.chat)

  public init(
    closings: ClosingStore, wire: any DidCloser,
    isMailbox: @escaping @Sendable (String) async throws -> Bool,
    isClosed: @escaping @Sendable (String) async throws -> Bool,
    maximum: @escaping @Sendable () -> Bool, ask: @escaping @Sendable () async throws -> Void,
    again: @escaping @Sendable () -> Int64 = { Int64.random(in: OwedCloses.againAfter) },
    clock: any NyxClock = SystemClock()
  ) {
    self.closings = closings
    self.wire = wire
    self.isMailbox = isMailbox
    self.isClosed = isClosed
    self.maximum = maximum
    self.ask = ask
    self.again = again
    self.clock = clock
  }

  /// Owes the closings of the removed device `ownDeviceId`. Those on a mailbox are held unless
  /// `atOnce`, which only the person chooses: they go below Maximum and wait at it.
  public func owe(ownDeviceId: String, atOnce: Bool = false) async throws {
    if atOnce { try await closings.choose(ownDeviceId: ownDeviceId) }
    var free: [String] = []
    var held: [String] = []
    for row in try await closings.closings(ownDeviceId: ownDeviceId)
    where row.owedAt == nil || row.owedAt == Self.heldBack {
      if !atOnce, try await isMailbox(row.via) {
        held.append(row.did)
      } else {
        free.append(row.did)
      }
    }
    if !free.isEmpty { try await closings.owe(free, at: clock.currentTimeMillis) }
    // Marked all the same: it is how the device is known to be removed
    if !held.isEmpty { try await closings.owe(held, at: Self.heldBack) }
  }

  /// The person says the removed devices were lost or stolen: what is held for them is due now.
  public func hurry() async throws {
    let owing = try await closings.closingsOfOwingDevices()
    // The choice is said of every removed device: none of them is listed any more
    for ownDeviceId in Set(owing.map(\.ownDeviceId)) {
      try await closings.choose(ownDeviceId: ownDeviceId)
    }
    let held = owing.filter { $0.owedAt == Self.heldBack }.map(\.did)
    if !held.isEmpty { try await closings.owe(held, at: clock.currentTimeMillis) }
  }

  /// The mailboxes of ours on which a closing waits to be presented.
  public func dueMailboxes() async throws -> Set<String> {
    let now = clock.currentTimeMillis
    let level = try await level()
    var due: Set<String> = []
    for (row, mailbox) in try await routed(maximum: level.maximum) {
      if let mailbox, Self.isDue(row, mailbox, level, now) { due.insert(mailbox) }
    }
    return due
  }

  /// The retry of a main connection.
  public func run() async { await run(up: nil) }

  /// A link mailbox authenticated: what goes on it goes now.
  public func run(onLink did: String) async { await run(up: did) }

  private func run(up: String?) async {
    do {
      try await lock.withLock { try await present(up) }
    } catch {
      // What was not presented stays owed. The type only: a message can quote a DID
      log.warning("Closings were not presented: \(errorTypeName(error))")
    }
  }

  private func present(_ up: String?) async throws {
    if up == nil { try await ask() }
    var left = try await due(up)
    let next = clock.currentTimeMillis + again()
    while !left.isEmpty {
      let frame = Array(left.prefix(batch))
      switch try await wire.close(frame.map(\.sig), mailbox: up) {
      case .answered(let results, let retryAfter):
        unavailable = false
        try await settle(frame, results, retryAfter: retryAfter, next: next)
      case .rateLimited(let retryAfter):
        return try await later(left, seconds: retryAfter ?? Self.rateLimitedSeconds)
      case .unavailable(let retryAfter):
        // A frame the store could not take in time goes again under a new id, and smaller when
        // that keeps happening
        if unavailable { batch = max(1, frame.count / 2) }
        unavailable = true
        return try await later(left, seconds: retryAfter ?? Self.unavailableSeconds)
      case .notTaken:
        return
      }
      left.removeFirst(frame.count)
    }
  }

  /// What is due on the socket `up`, the account DIDs last.
  private func due(_ up: String?) async throws -> [DeviceClosingRecord] {
    let now = clock.currentTimeMillis
    let level = try await level()
    let owed = try await routed(maximum: level.maximum)
    var accounts: [DeviceClosingRecord] = []
    var others: [DeviceClosingRecord] = []
    for (row, mailbox) in owed where Self.isDue(row, mailbox, level, now) {
      guard mailbox.map({ CodeUnitKey($0) }) == up.map({ CodeUnitKey($0) }) else { continue }
      if row.account { accounts.append(row) } else { others.append(row) }
    }
    let sending = Set(others.map { CodeUnitKey($0.did) })
    // Every other DID of the device that can go has been presented or goes ahead of it
    let last = accounts.filter { account in
      let ofDevice = owed.filter {
        $0.row.ownDeviceId == account.ownDeviceId && !$0.row.account
      }
      // With every other DID on a mailbox the device was linked at Maximum: its account on the
      // main connection would tie those chats to ours
      if level.maximum && !ofDevice.contains(where: { $0.mailbox == nil }) { return false }
      let rest = ofDevice.filter { Self.canGo($0.row, $0.mailbox, level) }
      return !rest.isEmpty
        && rest.allSatisfy {
          sending.contains(CodeUnitKey($0.row.did))
            || !Self.isDue($0.row, $0.mailbox, level, now)
        }
    }
    return others + last
  }

  private func settle(
    _ frame: [DeviceClosingRecord], _ results: [CloseResult], retryAfter: Int64?, next: Int64
  ) async throws {
    let answers = zip(frame, results)
    let taken = answers.filter { $0.1 != .later }.map(\.0.did)
    if !taken.isEmpty { try await closings.owe(taken, at: next) }
    try await later(
      answers.filter { $0.1 == .later }.map(\.0), seconds: retryAfter ?? Self.rateLimitedSeconds)
  }

  /// What the mediator did not take goes again in `seconds`. A held row stays held, so that at
  /// Maximum it waits for the person's choice as before.
  private func later(_ rows: [DeviceClosingRecord], seconds: Int64) async throws {
    if rows.isEmpty { return }
    // The wait is the server's word: one out of range is the longest we keep to ourselves
    let wait = min(max(seconds, 0), Self.againAfter.upperBound / 1000)
    let at = clock.currentTimeMillis + wait * 1000
    var timed: [String] = []
    for row in rows {
      if row.owedAt == Self.heldBack {
        notBefore[CodeUnitKey(row.did)] = at
      } else {
        timed.append(row.did)
      }
    }
    if !timed.isEmpty { try await closings.owe(timed, at: at) }
  }

  /// The level, the devices the person chose to cut at once, and when a held row that was not
  /// taken may go again.
  private struct Level {
    let maximum: Bool
    let chosen: Set<String>
    let notBefore: [CodeUnitKey: Int64]
  }

  private func level() async throws -> Level {
    let chosen = try await closings.chosen()
    return Level(maximum: maximum(), chosen: chosen, notBefore: notBefore)
  }

  /// Whether `row`, which goes on `mailbox`, can be presented at this level at all: one of a
  /// removed device, and at Maximum neither held back nor on a mailbox without the person's choice.
  private static func canGo(_ row: DeviceClosingRecord, _ mailbox: String?, _ level: Level) -> Bool
  {
    if row.owedAt == nil { return false }
    if !level.maximum { return true }
    return row.owedAt != heldBack && (mailbox == nil || level.chosen.contains(row.ownDeviceId))
  }

  private static func isDue(
    _ row: DeviceClosingRecord, _ mailbox: String?, _ level: Level, _ now: Int64
  ) -> Bool {
    guard canGo(row, mailbox, level), let at = row.owedAt else { return false }
    // Held back: it is due as soon as it can go, and stays marked until the mediator takes it
    if at != heldBack { return at <= now }
    return level.notBefore[CodeUnitKey(row.did)].map { $0 <= now } ?? true
  }

  /// The closings of removed devices that have a socket to go on, each with its mailbox.
  private func routed(
    maximum: Bool
  ) async throws -> [(row: DeviceClosingRecord, mailbox: String?)] {
    var routed: [(row: DeviceClosingRecord, mailbox: String?)] = []
    for row in try await closings.closingsOfOwingDevices() {
      let mailbox = try await mailbox(of: row, maximum: maximum)
      // A mailbox that is over, as a deleted chat's becomes, is never dialled again: waited for,
      // it would hold back the account's closing for good
      if let mailbox, try await isClosed(mailbox) { continue }
      routed.append((row, mailbox))
    }
    return routed
  }

  /// The mailbox on whose link this closing goes, nil for the main connection.
  private func mailbox(of row: DeviceClosingRecord, maximum: Bool) async throws -> String? {
    if !maximum && row.link { return nil }
    return try await isMailbox(row.via) ? row.via : nil
  }
}
