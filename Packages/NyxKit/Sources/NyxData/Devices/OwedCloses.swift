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
/// cut at once. Below Maximum every closing is owed, and that of a link pair that is a mailbox goes
/// on the main connection, as the pair never leaves its mailbox. The account DID goes after every
/// other owed DID of its device, and never alone. A closing the mediator answered with `ok` or
/// `invalid` is kept and presented again about a week later: a mediator restored from an older copy
/// would have forgotten it, and `invalid` is also what a DID it could not resolve gets.
public actor OwedCloses: UnlinkRetry {
  /// Marks a closing of a removed device that is held back while the level is Maximum.
  static let heldBack = Int64.max
  private static let day: Int64 = 24 * 60 * 60 * 1000
  public static let againAfter: Range<Int64> = (5 * day)..<(9 * day)
  private static let rateLimitedSeconds: Int64 = 3600
  private static let unavailableSeconds: Int64 = 60

  private let closings: ClosingStore
  private let wire: any DidCloser
  private let isMailbox: @Sendable (String) async throws -> Bool
  private let maximum: @Sendable () -> Bool
  private let ask: @Sendable () async throws -> Void
  private let again: @Sendable () -> Int64
  private let clock: any NyxClock
  private let lock = AsyncLock()
  private var batch = LinkItems.maxClosings
  private var unavailable = false
  private let log = NyxLog(.chat)

  public init(
    closings: ClosingStore, wire: any DidCloser,
    isMailbox: @escaping @Sendable (String) async throws -> Bool,
    maximum: @escaping @Sendable () -> Bool, ask: @escaping @Sendable () async throws -> Void,
    again: @escaping @Sendable () -> Int64 = { Int64.random(in: OwedCloses.againAfter) },
    clock: any NyxClock = SystemClock()
  ) {
    self.closings = closings
    self.wire = wire
    self.isMailbox = isMailbox
    self.maximum = maximum
    self.ask = ask
    self.again = again
    self.clock = clock
  }

  /// Owes the closings of the removed device `ownDeviceId`. At Maximum those on a mailbox wait
  /// unless `atOnce`, which only the person chooses.
  public func owe(ownDeviceId: String, atOnce: Bool = false) async throws {
    let isMaximum = maximum()
    var free: [String] = []
    var held: [String] = []
    for row in try await closings.closings(ownDeviceId: ownDeviceId)
    where row.owedAt == nil || row.owedAt == Self.heldBack {
      if !atOnce, isMaximum, try await isMailbox(row.via) {
        held.append(row.did)
      } else {
        free.append(row.did)
      }
    }
    if !free.isEmpty { try await closings.owe(free, at: clock.currentTimeMillis) }
    // Marked all the same: it is how the device is known to be removed once the level is lowered
    if !held.isEmpty { try await closings.owe(held, at: Self.heldBack) }
  }

  /// The mailboxes of ours on which a closing waits to be presented.
  public func dueMailboxes() async throws -> Set<String> {
    let now = clock.currentTimeMillis
    let isMaximum = maximum()
    var due: Set<String> = []
    for row in try await closings.closingsOfOwingDevices() where Self.isDue(row, now) {
      if let mailbox = try await mailbox(of: row, maximum: isMaximum) { due.insert(mailbox) }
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
    let isMaximum = maximum()
    // What waited while the level was Maximum is owed with the rest below it
    if !isMaximum {
      let waiting = try await closings.closingsOfOwingDevices()
        .filter { $0.owedAt == Self.heldBack }.map(\.did)
      if !waiting.isEmpty { try await closings.owe(waiting, at: clock.currentTimeMillis) }
    }
    var left = try await due(up, maximum: isMaximum)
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
  private func due(_ up: String?, maximum: Bool) async throws -> [DeviceClosingRecord] {
    let now = clock.currentTimeMillis
    let owed = try await closings.closingsOfOwingDevices()
    var accounts: [DeviceClosingRecord] = []
    var others: [DeviceClosingRecord] = []
    for row in owed where Self.isDue(row, now) {
      let mailbox = try await mailbox(of: row, maximum: maximum)
      guard mailbox.map({ CodeUnitKey($0) }) == up.map({ CodeUnitKey($0) }) else { continue }
      if row.account { accounts.append(row) } else { others.append(row) }
    }
    let sending = Set(others.map { CodeUnitKey($0.did) })
    // Every other owed DID of the device has been presented or goes ahead of it; one that is not
    // owed at Maximum is not waited for
    let last = accounts.filter { account in
      let rest = owed.filter {
        $0.ownDeviceId == account.ownDeviceId && !$0.account && $0.owedAt != nil
          && $0.owedAt != Self.heldBack
      }
      return !rest.isEmpty
        && rest.allSatisfy { sending.contains(CodeUnitKey($0.did)) || !Self.isDue($0, now) }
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

  private func later(_ rows: [DeviceClosingRecord], seconds: Int64) async throws {
    if rows.isEmpty { return }
    // The wait is the server's word: one out of range is the longest we keep to ourselves
    let wait = min(max(seconds, 0), Self.againAfter.upperBound / 1000)
    try await closings.owe(rows.map(\.did), at: clock.currentTimeMillis + wait * 1000)
  }

  private static func isDue(_ row: DeviceClosingRecord, _ now: Int64) -> Bool {
    row.owedAt.map { $0 <= now } ?? false
  }

  /// The mailbox on whose link this closing goes, nil for the main connection.
  private func mailbox(of row: DeviceClosingRecord, maximum: Bool) async throws -> String? {
    if !maximum && row.link { return nil }
    return try await isMailbox(row.via) ? row.via : nil
  }
}
