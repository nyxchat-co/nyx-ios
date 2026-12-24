import Foundation
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxPersistence
import NyxProtocol

/// The `fund` frame of one request, over the control client.
protocol PayFundSending: Sendable {
  func fund(_ items: [PayFundCodec.Item]) async throws -> PayFundClient.Reply
}

extension PayFundClient: PayFundSending {}

/// Where a mark is put on: the main socket, or the socket of the one mailbox that owns the DID. A
/// mailbox DID is never put on the main socket, and no frame holds the DIDs of two mailboxes.
public struct PayMailboxRouting: Sendable {
  /// The socket that carries `did`'s mark. A DID that cannot be placed is `.unknown`, never the
  /// main socket.
  let socket: @Sendable (String) async -> MarkSocket
  let client: @Sendable (String) -> any PayFundSending

  init(
    socket: @escaping @Sendable (String) async -> MarkSocket,
    client: @escaping @Sendable (String) -> any PayFundSending
  ) {
    self.socket = socket
    self.client = client
  }

  /// A frame is written only on a mailbox link that is up: the funder never wakes a link, so a
  /// renewal cannot dial the mailboxes one after the other.
  public init(
    socket: @escaping @Sendable (String) async -> MarkSocket, control: any WhistleControl,
    isUp: @escaping @Sendable (String) -> Bool
  ) {
    let linked = LinkedOnlyControl(control: control, isUp: isUp)
    self.init(
      socket: socket,
      client: {
        PayFundClient(
          mailboxDid: $0, control: linked, timeout: AppConstants.Whistle.closeWaitForLink)
      })
  }
}

/// A control that answers `notConnected` for a mailbox whose link is not up, instead of waking it.
struct LinkedOnlyControl: WhistleControl {
  let control: any WhistleControl
  let isUp: @Sendable (String) -> Bool

  func request(
    whistleDid: String, type: String, requires: Set<MediatorFeature>, members: JSONObject,
    id: String?, timeout: Duration
  ) async throws -> ControlReply {
    guard isUp(whistleDid) else {
      return ControlReply(result: .notSent(.notConnected), connectionId: 0)
    }
    return try await control.request(
      whistleDid: whistleDid, type: type, requires: requires, members: members, id: id,
      timeout: timeout)
  }

  func authentications() -> AsyncStream<String> { control.authentications() }
}

/// Puts marks on DIDs with the wallet's tokens: the answer of the send paths to a
/// `payment_required` NACK (`docs/protocols/pay.md`, "Fund").
///
/// One request at a time, from the first token it sets aside to the last answer, so two sends
/// never take the same token. Each token is set aside for its mark in the wallet before the frame
/// is written: a frame whose answer was lost is written again with the same token for the same
/// mark, and the mediator's `spent` for such a token means the mark stands. A `spent` for any
/// other token (one restored from a backup, or spent elsewhere) only burns it, and the mark is
/// funded again with the next one. A token that comes back stays with the socket that showed it
/// (`PayStore`).
public actor PayFunder: PayFunding {
  /// How many rounds one chunk of marks takes: a token the mediator did not take is replaced, so a
  /// wallet restored from a backup with spent tokens in it still gets through.
  static let rounds = 8

  /// The part of a month's tokens that invites never take, one in this many: a person who opens the QR
  /// screen all day must still be able to write.
  static let inviteReserve = 4

  /// An invite made this recently may be on the screen.
  static let inviteShown = Int64(10 * 60 * 1000)

  private let store: PayStore
  private let client: any PayFundSending
  private let routing: PayMailboxRouting?
  private let currentEpoch: @Sendable () -> PayEpoch
  private let hold: PayMarkHold?
  private let lock = AsyncLock()
  private let log: NyxLog

  init(
    store: PayStore, client: any PayFundSending, routing: PayMailboxRouting? = nil,
    currentEpoch: @escaping @Sendable () -> PayEpoch, hold: PayMarkHold? = nil,
    log: NyxLog = NyxLog(.pay)
  ) {
    self.store = store
    self.client = client
    self.routing = routing
    self.currentEpoch = currentEpoch
    self.hold = hold
    self.log = log
  }

  public func fund(required: [PayMark], optional: [PayMark]) async -> PayFundResult {
    let routing = routing
    return await run(
      required: required, optional: optional, epoch: currentEpoch().id, forget: true,
      socketOf: { mark in
        guard let routing else { return .main }
        return await routing.socket(mark.did)
      })
  }

  public func fundIfMissing(_ marks: [PayMark]) async -> PayFundResult {
    let routing = routing
    return await run(
      required: marks, optional: [], epoch: currentEpoch().id, forget: false,
      socketOf: { mark in
        guard let routing else { return .main }
        return await routing.socket(mark.did)
      })
  }

  public func fundIfMissing(_ marks: [PayMark], on socket: MarkSocket) async -> PayFundResult {
    await run(
      required: marks, optional: [], epoch: currentEpoch().id, forget: false,
      socketOf: named(socket))
  }

  public func fund(required: [PayMark], optional: [PayMark], on socket: MarkSocket) async
    -> PayFundResult
  {
    await run(
      required: required, optional: optional, epoch: currentEpoch().id, forget: true,
      socketOf: named(socket))
  }

  /// The socket the caller names, but never the main one for a DID a mailbox is known to carry.
  private func named(_ socket: MarkSocket) -> @Sendable (PayMark) async -> MarkSocket {
    let routing = routing
    return { mark in
      guard socket == .main, case .mailbox? = await routing?.socket(mark.did) else { return socket }
      return .unknown
    }
  }

  /// The marks of `dids` that stand for `current` on `socket` and are missing in `next`, in the order
  /// of `dids`.
  ///
  /// A mark goes on the socket it was put on before, never on one looked up now: a chat that is gone
  /// cannot turn a mailbox's mark into a main-socket one.
  func toRenew(from current: PayEpoch, to next: PayEpoch, dids: [String], on socket: MarkSocket)
    async throws -> [PayMark]
  {
    let funded = try await store.fundedMarks(epoch: current.id).filter { $0.socket == socket }
    let byDid = Dictionary(grouping: funded.map(\.mark), by: \.did)
    var marks: [PayMark] = []
    for mark in dids.flatMap({ byDid[$0] ?? [] }) where !marks.contains(mark) {
      if try await !store.isFunded(mark, epoch: next.id) { marks.append(mark) }
    }
    return marks
  }

  /// Puts `marks` on `next`, with tokens of `next`: the renewal that keeps a chat sendable across the
  /// month's turn. This never wakes a link.
  func renew(_ marks: [PayMark], to next: PayEpoch, on socket: MarkSocket) async -> PayFundResult {
    await run(
      required: marks, optional: [], epoch: next.id, forget: false, socketOf: { _ in socket })
  }

  /// Marks `dids` for `epoch` on `socket`, those that have no mark yet.
  func mark(_ dids: [String], epoch: PayEpoch, on socket: MarkSocket) async {
    _ = await run(
      required: [], optional: dids.map { PayMark(did: $0, kind: .in) }, epoch: epoch.id,
      forget: false, socketOf: { _ in socket })
  }

  /// The newest invites go first when the wallet is short. The marks go on the main socket, so the
  /// caller leaves out the invites of mailboxes.
  public func fundInvites(_ invites: [OpenInvite]) async {
    let current = currentEpoch()
    var invites = invites
    if let hold, hold.left > 0 {
      invites = invites.suffix(1).filter { hold.nowMillis() - $0.made < Self.inviteShown }
    }
    do {
      for epoch in [current, current.next] {
        let marks = invites.filter { $0.until >= epoch.startMillis }
          .map { PayMark(did: $0.did, kind: .in) }
        if marks.isEmpty { continue }
        try await lock.withLock {
          var missing: [PayMark] = []
          for mark in marks {
            if try await !store.isFunded(mark, epoch: epoch.id) { missing.append(mark) }
          }
          let reserve = try await store.tokenCount(epoch: epoch.id) / Self.inviteReserve
          let spare = try await store.freeCount(epoch: epoch.id, on: .main) - reserve
          if missing.isEmpty || spare <= 0 { return }
          _ = try await fundLocked(
            required: [], optional: missing.suffix(spare), epoch: epoch.id, forget: false,
            ofInvites: true, socketOf: { _ in .main })
        }
      }
    } catch is CancellationError {
      return
    } catch {
      log.warning("The invites were not marked (\(errorTypeName(error)))")
    }
  }

  public func keepInviteMark(of did: String) async {
    do {
      try await lock.withLock { try await store.keepInviteMark(did: did) }
    } catch {
      log.warning("The mark of an accepted invite was not kept (\(errorTypeName(error)))")
    }
  }

  /// Forgets every mark that names one of `dids`, or that was put on the socket of one.
  public func forgetMarks(of dids: [String]) async {
    do {
      try await lock.withLock {
        for did in dids { try await store.forgetFunded(did: did) }
      }
    } catch {
      log.warning("Marks were not forgotten (\(errorTypeName(error)))")
    }
  }

  private func run(
    required: [PayMark], optional: [PayMark], epoch: String, forget: Bool,
    socketOf: @escaping @Sendable (PayMark) async -> MarkSocket
  ) async -> PayFundResult {
    do {
      return try await lock.withLock {
        try await fundLocked(
          required: required, optional: optional, epoch: epoch, forget: forget, socketOf: socketOf)
      }
    } catch is CancellationError {
      return .unavailable
    } catch {
      log.warning("Funding failed (\(errorTypeName(error)))")
      return .unavailable
    }
  }

  private func fundLocked(
    required: [PayMark], optional: [PayMark], epoch: String, forget: Bool,
    ofInvites: Bool = false, socketOf: @Sendable (PayMark) async -> MarkSocket
  ) async throws -> PayFundResult {
    var all: [PayMark] = []
    for mark in required + optional where !all.contains(mark) { all.append(mark) }
    if forget { try await store.forgetFunded(all, epoch: epoch) }
    var wanted: [PayMark] = []
    for mark in all {
      if try await !store.isFunded(mark, epoch: epoch) { wanted.append(mark) }
    }

    var standing = Set<PayMark>()
    var stopped: PayFundResult = .funded
    groups: for (socket, marks) in await bySocket(wanted, socketOf: socketOf) {
      let sender: any PayFundSending
      switch socket {
      case .main:
        sender = client
      case .mailbox(let did):
        guard let routing else {
          stopped = .unavailable
          continue groups
        }
        sender = routing.client(did)
      case .unknown:
        continue groups
      }
      for start in stride(from: 0, to: marks.count, by: PayFundCodec.maxItems) {
        let chunk = Array(marks[start..<min(start + PayFundCodec.maxItems, marks.count)])
        let outcome = try await fundChunk(
          chunk, epoch: epoch, socket: socket, ofInvites: ofInvites, client: sender)
        standing.formUnion(outcome.standing)
        if outcome.stopped != .funded {
          if stopped != .noToken { stopped = outcome.stopped }
          // Without a token no socket can pay; a socket that is down does not hold the others back
          if outcome.stopped == .noToken { break groups }
          continue groups
        }
      }
    }
    // A required mark that was dropped for want of a socket is not standing either
    let missing = wanted.contains { required.contains($0) && !standing.contains($0) }
    return missing ? (stopped == .funded ? .unavailable : stopped) : .funded
  }

  /// The marks grouped by the socket that carries them, the main one first, each group in order. A
  /// mark with no known socket is left out: it goes nowhere, and never to the main socket.
  private func bySocket(
    _ marks: [PayMark], socketOf: @Sendable (PayMark) async -> MarkSocket
  ) async -> [(MarkSocket, [PayMark])] {
    var groups: [(MarkSocket, [PayMark])] = []
    for mark in marks {
      let socket = await socketOf(mark)
      if socket == .unknown {
        log.warning("A mark has no socket and was dropped")
        continue
      }
      if let index = groups.firstIndex(where: { $0.0 == socket }) {
        groups[index].1.append(mark)
      } else {
        groups.append((socket, [mark]))
      }
    }
    return groups.sorted { $0.0 == .main && $1.0 != .main }
  }

  private func fundChunk(
    _ marks: [PayMark], epoch: String, socket: MarkSocket, ofInvites: Bool,
    client: any PayFundSending
  )
    async throws -> (
      standing: Set<PayMark>, stopped: PayFundResult
    )
  {
    var standing = Set<PayMark>()
    var pending = marks
    for _ in 0..<Self.rounds where !pending.isEmpty {
      let slots = try await store.reserve(marks: pending, epoch: epoch, on: socket)
      if slots.isEmpty { return (standing, .noToken) }
      let items = slots.map {
        PayFundCodec.Item(
          did: $0.mark.did, kind: $0.mark.kind.rawValue, token: Base64Url.encode($0.token.bytes))
      }
      switch try await client.fund(items) {
      case .answers(let answers):
        var burnt: [Int64] = []
        var kept: [Int64] = []
        var done: [PayMark] = []
        var retry: [PayMark] = []
        var gone = false
        for (slot, answer) in zip(slots, answers) {
          switch answer {
          case .ok:
            burnt.append(slot.token.id)
            done.append(slot.mark)
          case .already:
            kept.append(slot.token.id)
            done.append(slot.mark)
          case .spent:
            burnt.append(slot.token.id)
            if slot.resumed { done.append(slot.mark) } else { retry.append(slot.mark) }
          case .invalid:
            burnt.append(slot.token.id)
            retry.append(slot.mark)
          case .gone:
            kept.append(slot.token.id)
            gone = true
          }
        }
        try await store.markSpent(ids: burnt)
        try await store.keep(ids: kept, for: socket)
        try await store.recordFunded(done, epoch: epoch, on: socket, ofInvites: ofInvites)
        standing.formUnion(done)
        if gone { return (standing, .unavailable) }
        let sent = Set(slots.map(\.mark))
        pending = retry + pending.filter { !sent.contains($0) }
      case .unanswered:
        return (standing, .unavailable)
      case .rateLimited:
        // What an earlier frame may have used up stays set aside for its mark
        try await store.keep(ids: slots.filter { !$0.resumed }.map(\.token.id), for: socket)
        return (standing, .unavailable)
      case .notSent:
        let fresh = slots.filter { !$0.resumed }
        try await store.keep(ids: fresh.filter(\.shown).map(\.token.id), for: socket)
        try await store.release(ids: fresh.filter { !$0.shown }.map(\.token.id))
        return (standing, .unavailable)
      }
    }
    return (standing, pending.isEmpty ? .funded : .unavailable)
  }
}
