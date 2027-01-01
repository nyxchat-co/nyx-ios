import Foundation
import NyxFoundation

/// A source of chance that a test can script: a number in `0..<1` each time it is asked.
public struct MailboxChance: Sendable {
  private let unit: @Sendable () -> Double

  public init(_ unit: @escaping @Sendable () -> Double) {
    self.unit = unit
  }

  public static let system = MailboxChance { Double.random(in: 0..<1) }

  /// A whole number in `range`.
  func value(in range: ClosedRange<Int64>) -> Int64 {
    let span = Double(range.upperBound - range.lowerBound + 1)
    return min(range.upperBound, range.lowerBound + Int64(unit() * span))
  }

  func shuffled<Element>(_ items: [Element]) -> [Element] {
    var items = items
    for index in items.indices.reversed() where index > 0 {
      items.swapAt(index, Int(value(in: 0...Int64(index))))
    }
    return items
  }

  func pick<Element>(_ items: [Element]) -> Element? {
    items.isEmpty ? nil : items[Int(value(in: 0...Int64(items.count - 1)))]
  }

  func exponential(mean: Double) -> Double { -mean * log(1 - unit()) }
}

/// Which mailbox links are up while the app is open (`docs/protocols/mailboxes.md`, "Connection
/// strategy"). The rule is never one live socket per contact, and never one socket for two
/// mailboxes:
/// - at most `AppConstants.Mailbox.hotMax` links at once; the chat on screen is pinned and is never
///   the one that makes room, and a link with no frame for `mailboxIdleClose` closes;
/// - a link dials for a tag hit, a send, a pin and the sweep;
/// - catch-up after a hit: the pinned chat at once, the others in random order, the first after 0
///   to 3 s, then gaps that average 8 s within 2 to 30 s;
/// - the sweep, for frames that are never hinted and to keep the 90-day stamp alive: one mailbox at
///   a time, the least recently connected first with a random pick among the oldest quarter, gaps
///   of 30 to 90 s. A mailbox with traffic in the last 14 days is due once a day, any other once a
///   week. One that holds something the person did and has not sent yet, or one a hit did not
///   bring up, is due at once and goes ahead of the others, one mailbox per gap like them; once
///   the sweep has dialled it, it is due by its period again. One whose dial failed is passed over
///   while another is due;
/// - one that waits only for a link-up of its own to write first (`awaitingFirstWrite`) is the
///   sweep's at its turn even while its link is up, pinned or idle: hung up, then dialled, as a
///   link that stays up brings no link-up.
///
/// Links go up and down through a `MailboxDialer`; time and chance are parameters, so a test runs it
/// without waiting.
public actor MailboxScheduler {
  private let dialer: any MailboxDialer
  private let now: @Sendable () -> Int64
  /// When the session this scheduler runs for opened.
  private var startedAt: Int64 = 0
  private let sleep: @Sendable (Duration) async throws -> Void
  private let chance: MailboxChance

  private var lastFrameAt: [String: Int64] = [:]
  private var order: [String] = []
  private var dialing: [String: Task<Bool, Never>] = [:]
  private var pinned: String?
  /// The owing mailboxes the sweep has dialled: each goes ahead of the others once.
  private var sweptOwing: Set<String> = []
  /// The mailboxes a hit did not bring up: they owe it until their link comes up.
  private var unreached: Set<String> = []
  /// The mailboxes whose last dial failed: the sweep takes another due one first.
  private var failed: Set<String> = []
  private var tasks: [Task<Void, Never>] = []

  public init(
    dialer: any MailboxDialer,
    now: @escaping @Sendable () -> Int64 = { SystemClock().currentTimeMillis },
    sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
    chance: MailboxChance = .system
  ) {
    self.dialer = dialer
    self.now = now
    self.sleep = sleep
    self.chance = chance
  }

  /// The DIDs whose links are up, in the order they were first dialled.
  public var hot: [String] { order }

  /// Starts the idle check and the sweep.
  public func start() {
    guard tasks.isEmpty else { return }
    startedAt = now()
    tasks = [
      Task { [self] in
        while !Task.isCancelled {
          guard (try? await sleep(Self.idleCheck)) != nil else { return }
          await closeIdle()
        }
      },
      Task { [self] in
        while !Task.isCancelled {
          guard (try? await sleep(sweepGap())) != nil else { return }
          // A close that is due takes the turn of the sweep: one mailbox's traffic per gap
          if await dialer.closeNextDue() { continue }
          _ = await sweepOnce()
        }
      },
    ]
  }

  /// Stops both tasks and forgets the links: the session that ends takes them down, so none is up
  /// when the next one opens.
  public func stop() {
    for task in tasks { task.cancel() }
    tasks = []
    lastFrameAt = [:]
    order = []
    dialing = [:]
    sweptOwing = []
    unreached = []
    failed = []
  }

  /// The chat on screen is `did` (or none): its link comes up at once and is not the one that makes
  /// room.
  public func pin(_ did: String?) async {
    pinned = did
    if let did { _ = await bringUp(did) }
  }

  /// A send needs `did`'s link.
  public func send(_ did: String) async -> Bool { await bringUp(did) }

  /// A frame crossed `did`'s link, either way. A link the scheduler did not dial (a close, a
  /// rotation, an invite raised it) joins the hot set here and makes room like any other.
  public func touch(_ did: String) async {
    if lastFrameAt[did] != nil {
      lastFrameAt[did] = now()
    } else if dialing[did] == nil, await dialer.isUp(did), lastFrameAt[did] == nil,
      dialing[did] == nil
    {
      if let victim = reserve(did) { await dialer.hangUp(victim) }
    }
  }

  /// The slots `keys` hit: their mailboxes are caught up, the pinned one first. Returns the
  /// slots whose mailbox the catch-up did not bring up, because it was cancelled or the dial failed:
  /// those are still owed.
  @discardableResult
  public func hits(_ keys: Set<String>) async -> Set<String> {
    var owners: [String: String] = [:]
    for key in keys {
      if let did = await dialer.mailbox(of: key) { owners[key] = did }
    }
    guard !owners.isEmpty else { return [] }
    await dialer.woken(Set(owners.values))
    let held = await dialer.held()
    let kept = Set(owners.values).intersection(held)
    let left = await catchUp(Set(owners.values).subtracting(kept)).union(kept)
    // Not only at the next open session: the sweep owes each of them one turn
    unreached.formUnion(left)
    sweptOwing.subtract(left)
    return Set(owners.filter { left.contains($0.value) }.keys)
  }

  /// Catches up `dids`: the pinned one at once, the rest in random order with the first gap short
  /// and the next ones random. Returns the DIDs not brought up: those not reached when it is
  /// cancelled, and those whose dial failed.
  @discardableResult
  public func catchUp(_ dids: Set<String>) async -> Set<String> {
    // No turn is taken while Tor is down: links kept waiting would all dial in the second it
    // returned
    await dialer.awaitReady()
    if Task.isCancelled { return dids }
    var owed = Set<String>()
    if let pinned, dids.contains(pinned), await !bringUp(pinned) { owed.insert(pinned) }
    var first = true
    let rest = chance.shuffled(dids.filter { $0 != pinned }.sorted())
    for (index, did) in rest.enumerated() {
      let gap =
        first
        ? .milliseconds(
          chance.value(in: 0...AppConstants.Mailbox.catchUpFirstMax.wholeMilliseconds))
        : Self.catchUpGap(chance)
      guard (try? await sleep(gap)) != nil else { return owed.union(rest[index...]) }
      first = false
      if await !bringUp(did) { owed.insert(did) }
    }
    return owed
  }

  /// Closes every unpinned link that carried no frame for the idle time.
  public func closeIdle() async {
    let moment = now()
    let idle = order.filter {
      $0 != pinned
        && moment - (lastFrameAt[$0] ?? moment)
          >= AppConstants.Mailbox.mailboxIdleClose.wholeMilliseconds
    }
    for did in idle { await close(did) }
  }

  /// A mailbox the person asked for is owed its link at once: one that waits only for a link-up
  /// of its own is hung up and dialled for the sweep, now and not at a turn.
  public func serve(_ did: String) async {
    await dialer.awaitReady()
    if Task.isCancelled { return }
    let awaiting = await dialer.awaitingFirstWrite()
    // A dial under way brings its own link-up, and the sweep takes it again
    guard awaiting.contains(did), dialing[did] == nil else { return }
    forget(did)
    await dialer.hangUp(did)
    _ = await bringUp(did, forSweep: true)
  }

  /// Dials the next mailbox of the sweep, or none when none is due. Returns its DID.
  public func sweepOnce() async -> String? {
    guard await dialer.isReady() else { return nil }
    let report = await dialer.reportDue(openFor: .milliseconds(now() - startedAt))
    let held = await dialer.held()
    let awaiting = await dialer.awaitingFirstWrite()
    let boxes = await dialer.mailboxes().filter { !held.contains($0.did) }.map { box in
      unreached.contains(box.did) || box.did == report
        ? MailboxActivity(
          did: box.did, lastConnectedAtMs: box.lastConnectedAtMs,
          lastTrafficAtMs: box.lastTrafficAtMs, owes: true)
        : box
    }
    sweptOwing.formIntersection(boxes.filter(\.owes).map(\.did))
    guard
      let next = Self.nextSweep(
        boxes, hot: Set(order), awaiting: awaiting, swept: sweptOwing, failed: failed, now: now(),
        chance: chance)
    else { return nil }
    if boxes.contains(where: { $0.did == next && $0.owes }) { sweptOwing.insert(next) }
    // A dial under way brings its own link-up, and the next turn looks again
    if awaiting.contains(next), dialing[next] == nil {
      // Also a link this scheduler did not dial: the hang-up comes first, as a link that is up
      // returns early
      forget(next)
      await dialer.hangUp(next)
    }
    return await bringUp(next, forSweep: true) ? next : nil
  }

  /// Brings `did` up unless its link is up already. The slot in the hot set is taken before the
  /// dial is awaited, so two dials at once cannot both find room, and given back when it fails.
  private func bringUp(_ did: String, forSweep: Bool = false) async -> Bool {
    if lastFrameAt[did] != nil, dialing[did] == nil {
      if await dialer.isUp(did) {
        lastFrameAt[did] = now()
        return true
      }
      // The link went down without the scheduler hearing of it
      if dialing[did] == nil { forget(did) }
    }
    if let running = dialing[did] { return await running.value }
    let victim = reserve(did)
    let dial = Task { [dialer] in
      if let victim { await dialer.hangUp(victim) }
      return forSweep ? await dialer.dialForSweep(did) : await dialer.dial(did)
    }
    dialing[did] = dial
    let up = await dial.value
    dialing[did] = nil
    if !up {
      failed.insert(did)
      // Or the link would go on waiting, and dial beside every other that waited with it
      await dialer.giveUp(did)
      forget(did)
    } else {
      failed.remove(did)
      unreached.remove(did)
      if lastFrameAt[did] != nil { lastFrameAt[did] = now() }
    }
    return up
  }

  /// Takes a slot for `did`; when the set is full, the unpinned link that has been quiet longest
  /// leaves it and is returned to be hung up.
  private func reserve(_ did: String) -> String? {
    var victim: String?
    if order.count >= AppConstants.Mailbox.hotMax {
      victim = order.filter { $0 != pinned && dialing[$0] == nil }
        .min { (lastFrameAt[$0] ?? 0) < (lastFrameAt[$1] ?? 0) }
      if let victim { forget(victim) }
    }
    order.append(did)
    lastFrameAt[did] = now()
    return victim
  }

  private func forget(_ did: String) {
    lastFrameAt[did] = nil
    order.removeAll { $0 == did }
  }

  private func close(_ did: String) async {
    guard lastFrameAt.removeValue(forKey: did) != nil else { return }
    order.removeAll { $0 == did }
    await dialer.hangUp(did)
  }

  private func sweepGap() -> Duration {
    .milliseconds(
      chance.value(
        in: AppConstants.Mailbox.sweepGapMin
          .wholeMilliseconds...AppConstants.Mailbox.sweepGapMax
          .wholeMilliseconds))
  }

  static let idleCheck: Duration = .seconds(10)

  /// A gap with an exponential distribution of mean 8 s, held to 2 to 30 s.
  static func catchUpGap(_ chance: MailboxChance) -> Duration {
    AppConstants.Mailbox.catchUpGap(
      raw: chance.exponential(
        mean: Double(AppConstants.Mailbox.catchUpGapMean.wholeMilliseconds)))
  }

  /// The mailbox the sweep dials next, among those not in `hot` and due: one with traffic in the
  /// last 14 days and not connected for a day, any other not connected for a week, or one that owes
  /// something and that the sweep has not dialled for it yet (`swept`). Such an owing one is picked
  /// first, at random; otherwise the least recently connected come first, picked at random from the
  /// oldest quarter. One of `awaiting` is owing at every turn it is named, hot or dialled for it
  /// before. One of `failed`, whose last dial failed, is picked only when no other is due.
  /// Nil when none is due.
  static func nextSweep(
    _ mailboxes: [MailboxActivity], hot: Set<String>, awaiting: Set<String> = [],
    swept: Set<String> = [], failed: Set<String> = [], now: Int64, chance: MailboxChance
  ) -> String? {
    let window = AppConstants.Mailbox.sweepActiveWindow.wholeMilliseconds
    let active = AppConstants.Mailbox.sweepActivePeriod.wholeMilliseconds
    let idle = AppConstants.Mailbox.sweepIdlePeriod.wholeMilliseconds
    func owesNow(_ box: MailboxActivity) -> Bool {
      awaiting.contains(box.did) || box.owes && !swept.contains(box.did)
    }
    let all =
      mailboxes
      .filter { box in
        if awaiting.contains(box.did) { return true }
        let period = now - box.lastTrafficAtMs <= window ? active : idle
        return !hot.contains(box.did)
          && (owesNow(box) || now - box.lastConnectedAtMs >= period)
      }
      .sorted { $0.lastConnectedAtMs < $1.lastConnectedAtMs }
    let others = all.filter { !failed.contains($0.did) }
    let due = others.isEmpty ? all : others
    let owing = due.filter(owesNow)
    if !owing.isEmpty { return chance.pick(owing)?.did }
    guard !due.isEmpty else { return nil }
    let quarter = max(1, (due.count + 3) / 4)
    return chance.pick(Array(due.prefix(quarter)))?.did
  }
}
