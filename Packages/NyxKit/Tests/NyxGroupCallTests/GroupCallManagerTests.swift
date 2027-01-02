import Foundation
import NyxCallProtocol
import NyxDomain
import NyxFoundation
import NyxTestSupport
import Testing
import os

@testable import NyxGroupCall

/// What the manager does around the room: the start is announced once we are in it, and a hang-up
/// before that announces nothing.
@Suite(.timeLimit(.minutes(1)))
struct GroupCallManagerTests {
  private static let mailbox = "did:me"
  private static let grantBody = """
    {"sfu":"wss://sfu.example","token":"jwt","ice_transport_policy":"relay","ttl_s":600,\
    "ice_servers":[{"urls":["turns:turn.example:443?transport=tcp"],"username":"1:ab",\
    "credential":"c"}]}
    """

  private let log = OSAllocatedUnfairLock(initialState: [String]())
  private let isTor = OSAllocatedUnfairLock(initialState: false)
  private let connectEntered = AsyncStream.makeStream(of: Void.self)
  private let connectRelease = AsyncStream.makeStream(of: Void.self)
  private let roster = AsyncStream.makeStream(of: Set<String>.self)
  private let rows = Feed<[GroupCall]>()
  private static let now: Int64 = 1_800_000_000_000
  private let ended = OSAllocatedUnfairLock(initialState: [UUID]())
  private let started = OSAllocatedUnfairLock(initialState: [UUID]())
  private let flushRelease = AsyncStream.makeStream(of: Void.self)
  private let disconnectRelease = AsyncStream.makeStream(of: Void.self)
  private let joinHits = OSAllocatedUnfairLock(initialState: 0)
  private let joinCancelled = OSAllocatedUnfairLock(initialState: false)
  private let pids = OSAllocatedUnfairLock(initialState: [String]())
  /// How many of the next rooms do not come up.
  private let deadRooms = OSAllocatedUnfairLock(initialState: 0)
  /// The rooms made, in order.
  private let made = OSAllocatedUnfairLock(initialState: [StubMedia]())
  private let isOnSystem = OSAllocatedUnfairLock(initialState: true)
  /// The waits the manager began, each of which lasts until the test ends it.
  private let waits = OSAllocatedUnfairLock(
    initialState: [(ms: Int64, end: AsyncStream<Void>.Continuation)]())
  private let hidden = OSAllocatedUnfairLock(initialState: [String]())
  /// The call a look for one of the group finds, and what it waits for first.
  private let found = OSAllocatedUnfairLock<String?>(initialState: nil)
  private let look = AsyncStream.makeStream(of: Void.self)
  private let peeks = OSAllocatedUnfairLock(initialState: [GroupCallJoinReply]())
  private let clock = OSAllocatedUnfairLock(initialState: now)
  /// The calls of the group that are on when one starts.
  private let before = OSAllocatedUnfairLock(initialState: [GroupCall]())
  private let isLocked = OSAllocatedUnfairLock(initialState: false)
  /// Whether the look at the group of a new call waits, and for what.
  private let holdsContext = OSAllocatedUnfairLock(initialState: false)
  private let contextRelease = AsyncStream.makeStream(of: Void.self)
  private let lists = OSAllocatedUnfairLock(initialState: StubSeats.Lists())
  /// Our DID in the group, which a move of the chat changes.
  private let groupDid = OSAllocatedUnfairLock(initialState: "did:me")
  private let identities = Feed<[String: Data]>()
  /// What the manager did with the pairs a call holds, in order.
  private let pairs = OSAllocatedUnfairLock(initialState: [String]())
  /// The groups announced before a call of theirs is entered.
  private let introduced = OSAllocatedUnfairLock(initialState: [String]())
  /// Whether a member of the group can know this device once it was announced.
  private let isReached = OSAllocatedUnfairLock(initialState: true)
  /// Whether a member got the start of a call, or may have.
  private let startLeft = OSAllocatedUnfairLock(initialState: false)
  private let isOnMailbox = OSAllocatedUnfairLock(initialState: false)
  /// Whether nothing may be written from our seat yet.
  private let isHeld = OSAllocatedUnfairLock(initialState: false)
  private var seats: StubSeats { StubSeats(lists: lists, feed: identities) }
  /// The secret of the call we started.
  private let ourSecret = OSAllocatedUnfairLock<GroupCallSecret?>(initialState: nil)
  /// Whether this device has a session to seal in.
  private let canSeal = OSAllocatedUnfairLock(initialState: true)

  private func manager(
    blockConnect: Bool, joinable: GroupCall? = nil, blockFlush: Bool = false,
    blockDisconnect: Bool = false, ringing: UUID? = nil, busy: Bool = false, alone: Bool = false,
    joinTakes: Duration = .zero, blockLook: Bool = false,
    joinAnswers: Result<GroupCallJoinReply, GroupCallJoinRouteError> = .success(
      GroupCallJoinReply(status: 200, body: Data(grantBody.utf8))),
    onion: ScriptedRoute? = nil,
    control: ScriptedControl = ScriptedControl([.acked]),
    isMailbox: @escaping @Sendable (String) async throws -> Bool = { _ in true },
    packer: FakeFramePacker = FakeFramePacker()
  ) -> (GroupCallManager, StubMedia) {
    let log = log
    let isTor = isTor
    let room: @Sendable () -> StubMedia = {
      [
        entered = connectEntered.continuation, release = connectRelease.stream,
        disconnectRelease = disconnectRelease.stream, deadRooms
      ] in
      StubMedia(
        log: log, entered: entered, release: blockConnect ? release : nil,
        disconnectRelease: blockDisconnect ? disconnectRelease : nil, dead: deadRooms)
    }
    let media = room()
    let rooms = OSAllocatedUnfairLock(initialState: [media])
    let writer = FakeConnectionWriter()
    writer.answer { _ in false }
    let gate = scriptedGate(
      control: control, isMailbox: isMailbox,
      clearnet: ScriptedRoute(
        reply: joinAnswers, hits: joinHits, delay: joinTakes, cancelled: joinCancelled,
        peeks: peeks, pids: pids),
      onion: onion
        ?? ScriptedRoute(
          reply: .success(GroupCallJoinReply(status: 404, body: Data())),
          hits: OSAllocatedUnfairLock(initialState: 0)),
      writer: writer, packer: packer)
    let members = roster.stream
    let manager = GroupCallManager(
      gate: gate,
      store: StubStore(
        log: log, rows: rows, joinable: joinable, before: before, ourSecret: ourSecret),
      outbox: StubOutbox(
        log: log, release: blockFlush ? flushRelease.stream : nil, startLeft: startLeft),
      context: { [contextRelease = contextRelease.stream, holdsContext, log, groupDid] _ in
        if holdsContext.withLock({ $0 }) {
          log.withLock { $0.append("context") }
          for await _ in contextRelease { break }
        }
        let ours = groupDid.withLock { $0 }
        return GroupCallContext(
          ourDid: ours,
          members: [ours: GroupCallMemberInfo(name: "Me")]
            .merging(alone ? [:] : ["did:a": GroupCallMemberInfo(name: "Ana")]) { $1 })
      },
      members: { _ in members },
      makeMedia: { [made] in
        let next = rooms.withLock { $0.popLast() } ?? room()
        made.withLock { $0.append(next) }
        return next
      },
      makeChannel: { [canSeal] _ in IdentityChannel(canSeal: canSeal) },
      system: StubSystem(
        log: log, started: started, ended: ended, isOnSystem: isOnSystem), seats: seats,
      isOnMailbox: { [isOnMailbox] _ in isOnMailbox.withLock { $0 } },
      firstWriteHeld: { [isHeld] _ in isHeld.withLock { $0 } },
      keepPairsHeld: { [pairs] in pairs.withLock { $0.append("keep") } },
      releasePairs: { [pairs] in pairs.withLock { $0.append("release") } },
      introduce: { [introduced, isReached] id in
        introduced.withLock { $0.append(id) }
        return isReached.withLock { $0 }
      },
      leavesTor: { isTor.withLock { $0 } }, isLocked: { [isLocked] in isLocked.withLock { $0 } },
      holdSession: { held in log.withLock { $0.append("hold \(held)") } },
      takeRing: { $0 == "c" ? ringing : nil }, isBusy: { _ in busy },
      hide: { [hidden] id in hidden.withLock { $0.append(id) } },
      callToJoin: { [found, look = look.stream, log] _, left in
        log.withLock { $0.append("look without \(left)") }
        if blockLook { for await _ in look {} }
        return found.withLock { $0 }
      },
      nowMs: { [clock] in clock.withLock { $0 } },
      sleep: { [waits] ms in
        let (ended, end) = AsyncStream.makeStream(of: Void.self)
        waits.withLock { $0.append((ms, end)) }
        for await _ in ended {}
      })
    return (manager, media)
  }

  private var begun: [Int64] { waits.withLock { $0.map(\.ms) } }

  private func begun(_ ms: Int64) -> Int { begun.filter { $0 == ms }.count }

  /// Ends the waits of `ms` begun so far, once there is one.
  private func endWait(of ms: Int64) async {
    await waitUntil { begun(ms) > 0 }
    for wait in waits.withLock({ $0 }) where wait.ms == ms { wait.end.finish() }
  }

  private func waitUntil(
    _ isTrue: () async -> Bool, sourceLocation: SourceLocation = #_sourceLocation
  ) async {
    let deadline = ContinuousClock.now + .seconds(5)
    while await !isTrue() {
      guard ContinuousClock.now < deadline else {
        Issue.record("Timed out waiting", sourceLocation: sourceLocation)
        return
      }
      try? await Task.sleep(for: .milliseconds(1))
    }
  }

  /// What the room says, once the call has dealt with all of it.
  private func say(
    _ events: [GroupCallMediaEvent], in media: StubMedia,
    sourceLocation: SourceLocation = #_sourceLocation
  ) async {
    for event in events { media.feed.send(event) }
    await waitUntil({ media.feed.isHandled }, sourceLocation: sourceLocation)
  }

  /// The rows of the group's calls, once the call has seen them.
  private func tell(_ calls: [GroupCall], sourceLocation: SourceLocation = #_sourceLocation) async {
    rows.send(calls)
    await waitUntil({ rows.isHandled }, sourceLocation: sourceLocation)
  }

  /// Lets the tasks the manager started run, before a check that nothing came of them.
  private func drain() async {
    for _ in 0..<20 { await Task.detached(priority: .utility) {}.value }
  }

  private static let ana = GroupCallPid.make(secret: videoCall.secret!, groupDid: "did:a")
  private static let peer = GroupCallPeerSnapshot(
    pid: ana, muted: false, camera: false, speaking: false)

  /// The packet that proves Ana's pid to us, who are `ownPid`.
  private static func proof(to ownPid: String) -> GroupCallMediaEvent {
    proof(of: ana, to: ownPid)
  }

  private static func proof(of pid: String, root: String? = nil, to ownPid: String)
    -> GroupCallMediaEvent
  {
    let secret = videoCall.secret!
    let key = GroupCallDataMessage.key(
      call: "c", pid: pid, index: 0, key: Data(repeating: 5, count: 32))
    return .data(
      from: pid,
      payload: GroupCallPacket.seal(
        key.encoded(root: root), key: secret.dcKey, sender: pid,
        recipient: ownPid)!)
  }

  @Test("the start is announced after the room is connected, once")
  func announcedAfterConnect() async {
    let (manager, _) = manager(blockConnect: false)

    let entry = await manager.start(groupId: "g", video: false, warned: false)

    #expect(entry.callId != nil)
    let events = log.withLock { $0 }
    let connect = events.firstIndex(of: "connect")
    let insert = events.firstIndex(of: "insert")
    let owe = events.firstIndex(of: "oweStart")
    #expect(connect != nil && insert != nil && owe != nil)
    #expect(connect! < insert! && insert! < owe!)
    #expect(events.filter { $0 == "oweStart" }.count == 1)
    await manager.hangUp()
  }

  struct Refusal: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var busy = false
    var gone = false
    var alone = false
    /// What a start and a join come to, at a level whose IP question was not answered.
    let start: GroupCallEntry
    let join: GroupCallEntry
  }

  /// Each row has the facts of the rows below it too, so the order shows.
  static let refusals: [Refusal] = [
    Refusal(
      testDescription: "another call is on", busy: true, gone: true, alone: true,
      start: .failed(.busy), join: .failed(.busy)),
    Refusal(
      testDescription: "the call has ended, nobody else in the group", gone: true, alone: true,
      start: .failed(.unavailable), join: .failed(.gone)),
    Refusal(
      testDescription: "nothing but the IP question", start: .needsIpWarning,
      join: .needsIpWarning),
  ]

  @Test("a start or a join that is not taken says why, in one order", arguments: refusals)
  func refused(row: Refusal) async {
    let (manager, _) = manager(
      blockConnect: false, joinable: row.gone ? nil : Self.videoCall, busy: row.busy,
      alone: row.alone)
    isTor.withLock { $0 = true }

    #expect(await manager.start(groupId: "g", video: false, warned: false) == row.start)
    #expect(await manager.join(callId: "c", warned: false) == row.join)

    #expect(log.withLock { !$0.contains("reportStarted") })
    #expect(await !manager.isInCall)
  }

  struct Seated: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var seat: String? = "did:me-linked"
    var held = false
    let join: GroupCallEntry
  }

  static let seated: [Seated] = [
    Seated(testDescription: "a linked device", join: .started(callId: "c")),
    Seated(
      testDescription: "a linked device the group has no DID of", seat: nil,
      join: .failed(.notReady)),
    Seated(
      testDescription: "a linked device that may not write from its seat yet", held: true,
      join: .failed(.notReady)),
  ]

  @Test("a device joins from its seat, and without one it does not", arguments: seated)
  func joinsFromItsSeat(row: Seated) async {
    lists.withLock {
      $0.ours = row.seat
      $0.hasNone = row.seat == nil
    }
    isHeld.withLock { $0 = row.held }
    let (manager, _) = manager(blockConnect: false, joinable: Self.videoCall)

    #expect(await manager.join(callId: "c", warned: false) == row.join)
    // Only a join that has its seat tells the members of this device
    #expect(introduced.withLock { $0 } == (row.join == .started(callId: "c") ? ["g"] : []))
    await manager.hangUp()
  }

  @Test("a start from a device the group has no DID of is refused as not ready")
  func startWithoutASeat() async {
    lists.withLock {
      $0.ours = nil
      $0.hasNone = true
    }
    let (manager, _) = manager(blockConnect: false)

    #expect(
      await manager.start(groupId: "g", video: false, warned: false) == .failed(.notReady))
    #expect(log.withLock { !$0.contains("reportStarted") })
  }

  struct Opened: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var mailbox = false
    var held = false
  }

  static let opened: [Opened] = [
    Opened(testDescription: "at Standard"),
    Opened(testDescription: "of a chat on a mailbox", mailbox: true),
    Opened(testDescription: "not ready to write at Maximum", mailbox: true, held: true),
  ]

  @Test(
    "a linked device opens its room as its seat, and on the main socket only at Standard",
    arguments: opened)
  func opensAsTheSeat(row: Opened) async {
    lists.withLock { $0.ours = "did:me-linked" }
    isHeld.withLock { $0 = row.held }
    let control = ScriptedControl([.acked])
    let packer = FakeFramePacker()
    let mailbox = row.mailbox
    let (manager, _) = manager(
      blockConnect: false, control: control,
      isMailbox: { mailbox && $0 == "did:me-linked" }, packer: packer)

    let entry = await manager.start(groupId: "g", video: false, warned: true)

    let onMain = { packer.plaintexts.compactMap { $0.optJSONObject("body")?.optString("did") } }
    if row.held {
      #expect(entry == .failed(.notReady))
    } else {
      await waitUntil { !control.asked.isEmpty || !onMain().isEmpty }
    }
    #expect(onMain() == (row.mailbox || row.held ? [] : ["did:me-linked"]))
    #expect(
      control.asked.map { $0.members.optString("did") }
        == (row.mailbox && !row.held ? ["did:me-linked"] : []))
    await manager.hangUp()
  }

  struct Told: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let reached: Bool
    let left: Bool
    let ends: Bool
  }

  @Test(
    "a start no member can get ends the call as not ready and is taken back",
    arguments: [
      Told(testDescription: "a member knows this device", reached: true, left: false, ends: false),
      Told(
        testDescription: "nobody does, and the start left", reached: false, left: true,
        ends: false),
      Told(testDescription: "nobody does, and it waits", reached: false, left: false, ends: true),
    ])
  func startNobodyIsTold(row: Told) async {
    lists.withLock { $0.ours = "did:me-linked" }
    isReached.withLock { $0 = row.reached }
    startLeft.withLock { $0 = row.left }
    let (manager, _) = manager(blockConnect: false)

    _ = await manager.start(groupId: "g", video: false, warned: false)
    await waitUntil { log.withLock { $0.contains("flush") } }
    if row.ends { await waitUntil { await !manager.isInCall } }
    await drain()

    #expect(introduced.withLock { $0 } == ["g"])
    #expect(await manager.isInCall == !row.ends)
    let failure = await manager.observe().first { _ in true }?.failure
    #expect(failure == (row.ends ? .notReady : nil))
    #expect(log.withLock { $0.filter { $0 == "oweEnd" }.count } == (row.ends ? 1 : 0))
    await manager.hangUp()
  }

  @Test("a call is entered only once its group was announced")
  func announcedBeforeTheJoin() async {
    let (manager, _) = linkedManager()
    isReached.withLock { $0 = false }

    _ = await manager.join(callId: "c", warned: false)

    #expect(introduced.withLock { $0 } == ["g"])
    await manager.hangUp()
  }

  /// This device as a linked one, with a seat of its own.
  private func linkedManager() -> (GroupCallManager, StubMedia) {
    lists.withLock { $0.ours = "did:me-linked" }
    return manager(blockConnect: false, joinable: Self.videoCall)
  }

  private static let silent = GroupCallPeerSnapshot(
    pid: "x", muted: false, camera: false, speaking: false)

  @Test(
    "our other device in the room keeps a joiner past the proof wait, which starts anew after it")
  func ourDeviceIsSomebody() async {
    lists.withLock { $0.siblings = ["did:me-other"] }
    let (manager, media) = manager(blockConnect: false, joinable: Self.videoCall)
    _ = await manager.join(callId: "c", warned: false)
    await waitUntil { begun(30_000) == 2 }
    let sibling = Self.siblingPid
    await say([.peers([Self.snapshot(sibling), Self.silent]), .peerPresent(sibling)], in: media)

    await endWait(of: 30_000)
    await drain()
    #expect(await manager.isIn(callId: "c"))

    await say([.peerLeft(sibling), .peers([Self.silent])], in: media)
    await waitUntil { begun(30_000) == 3 }
    await endWait(of: 30_000)
    await waitUntil { await !manager.isIn(callId: "c") }

    #expect(hidden.withLock { $0 } == ["c"])
    #expect(log.withLock { !$0.contains("oweEnd") })
  }

  @Test(
    "a linked device waits five minutes from its first connection for a member it asked",
    arguments: [false, true])
  func waitsForAsked(reconnects: Bool) async {
    let (manager, media) = linkedManager()
    _ = await manager.join(callId: "c", warned: false)
    await say([.peers([Self.peer]), .peerJoined(Self.ana)], in: media)
    await waitUntil { begun(GroupCallLimits.proofAskedMs) == 1 && begun(30_000) == 3 }
    if reconnects {
      await say([.reconnecting, .reconnected(present: [Self.ana])], in: media)
      await waitUntil { begun(30_000) == 4 }
    }

    await endWait(of: 30_000)
    await drain()
    #expect(await manager.isIn(callId: "c"))
    #expect(begun(GroupCallLimits.proofAskedMs) == 1)

    await endWait(of: GroupCallLimits.proofAskedMs)
    await waitUntil { await !manager.isIn(callId: "c") }
    #expect(hidden.withLock { $0 } == ["c"])
    #expect(log.withLock { !$0.contains("oweEnd") })
  }

  @Test(
    "after an asked seat leaves the call stays twenty seconds more, then the button's starts one",
    arguments: [false, true])
  func askedSeatLeaves(someoneStays: Bool) async {
    let (manager, media) = linkedManager()
    _ = await manager.join(callId: "c", warned: false, from: .callButton(video: false))
    let others = someoneStays ? [Self.silent] : []
    await say([.peers([Self.peer] + others), .peerJoined(Self.ana)], in: media)
    await waitUntil { begun(GroupCallLimits.proofAskedMs) == 1 && begun(30_000) == 3 }
    // The proof wait is over, and only the ask keeps the call
    if someoneStays {
      await endWait(of: 30_000)
      await drain()
    }

    await say([.peerLeft(Self.ana), .peers(others)], in: media)
    await waitUntil { begun(20_000) == 1 }
    await drain()
    #expect(await manager.isIn(callId: "c"))

    await endWait(of: 20_000)
    await waitUntil { log.withLock { $0.contains("oweStart") } }
    #expect(hidden.withLock { $0 } == (someoneStays ? ["c"] : []))
    await manager.hangUp()
  }

  struct Note: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var linked = true
    var canSeal = true
    let isNamed: Bool
  }

  static let notes: [Note] = [
    Note(testDescription: "a linked device", isNamed: true),
    Note(testDescription: "the main device", linked: false, isNamed: false),
    Note(testDescription: "no session to the member", canSeal: false, isNamed: false),
  ]

  @Test(
    "a linked device names a member who did not answer its ask, until a seat of theirs proves",
    arguments: notes)
  func namesTheOutdated(row: Note) async {
    canSeal.withLock { $0 = row.canSeal }
    let (manager, media) =
      row.linked ? linkedManager() : manager(blockConnect: false, joinable: Self.videoCall)
    _ = await manager.join(callId: "c", warned: false)
    await say([.peers([Self.peer]), .peerJoined(Self.ana)], in: media)
    if row.isNamed { await waitUntil { begun(30_000) == 3 } }
    await endWait(of: 30_000)

    guard row.isNamed else {
      // Nothing was asked, so it leaves as any joiner who met nobody
      await waitUntil { await !manager.isIn(callId: "c") }
      #expect(await manager.observe().first { _ in true }?.needsUpdate == nil)
      return
    }
    let ana = GroupCallOutdated(memberDid: "did:a", name: "Ana")
    await waitUntil { await manager.observe().first { _ in true }?.needsUpdate == ana }
    await say([Self.proof(to: media.ownPid.withLock { $0 })], in: media)
    await waitUntil { await manager.observe().first { _ in true }?.needsUpdate == nil }
    await manager.hangUp()
  }

  @Test("unlinking our other device in the room starts the wait for a proof")
  func ourUnlinkedDeviceIsNobody() async {
    lists.withLock { $0.siblings = ["did:me-other"] }
    let (manager, media) = manager(blockConnect: false, joinable: Self.videoCall)
    _ = await manager.join(callId: "c", warned: false)
    await waitUntil { begun(30_000) == 2 }
    let sibling = Self.siblingPid
    await say([.peers([Self.snapshot(sibling)]), .peerPresent(sibling)], in: media)
    await endWait(of: 30_000)
    await drain()
    #expect(await manager.isIn(callId: "c"))

    // Its pid is still in the room
    lists.withLock { $0.siblings = [] }
    identities.send([:])

    await waitUntil { begun(30_000) == 3 }
    await endWait(of: 30_000)
    await waitUntil { await !manager.isIn(callId: "c") }
    #expect(hidden.withLock { $0 } == ["c"])
  }

  @Test(
    "a linked device waits no more for an asked member who left the group or was rekeyed",
    arguments: [false, true])
  func askedMemberGoes(isRekeyed: Bool) async {
    let (manager, media) = linkedManager()
    _ = await manager.join(callId: "c", warned: false)
    identities.send(["did:a": Data([1])])
    await waitUntil { identities.isHandled }
    await say([.peers([Self.peer]), .peerJoined(Self.ana)], in: media)
    await waitUntil { begun(GroupCallLimits.proofAskedMs) == 1 && begun(30_000) == 3 }
    // The proof wait is over, and only the ask keeps the call
    await endWait(of: 30_000)
    await drain()
    #expect(await manager.isIn(callId: "c"))

    if isRekeyed {
      // With no session under the new key, so nothing is asked again
      canSeal.withLock { $0 = false }
      identities.send(["did:a": Data([2])])
    } else {
      roster.continuation.yield([Self.mailbox])
    }

    await waitUntil { await !manager.isIn(callId: "c") }
    #expect(hidden.withLock { $0 } == ["c"])
  }

  @Test(
    "a linked device stays in the call when the chat's root moves, and leaves once it is out",
    arguments: [false, true])
  func rootMovesUnderTheCall(refusedSince: Bool) async {
    let (manager, _) = linkedManager()
    _ = await manager.join(callId: "c", warned: false)
    await waitUntil { begun(30_000) > 0 }

    // The level was raised during the call, which goes on
    lists.withLock { $0.refused = refusedSince }
    groupDid.withLock { $0 = "did:me-new" }
    roster.continuation.yield(["did:me-new", "did:a"])
    await drain()
    #expect(await manager.isIn(callId: "c"))

    roster.continuation.yield(["did:a"])
    await waitUntil { await !manager.isIn(callId: "c") }
  }

  @Test("two moves of the root in a row end nothing while the set of the first is read")
  func twoMovesOfTheRoot() async {
    let (manager, _) = linkedManager()
    _ = await manager.join(callId: "c", warned: false)
    await waitUntil { begun(30_000) > 0 }

    // The second move is stored before the set of the first is handled
    groupDid.withLock { $0 = "did:me-newer" }
    roster.continuation.yield(["did:me-new", "did:a"])
    await drain()
    #expect(await manager.isIn(callId: "c"))
    roster.continuation.yield(["did:me-newer", "did:a"])
    await drain()
    #expect(await manager.isIn(callId: "c"))

    roster.continuation.yield(["did:a"])
    await waitUntil { await !manager.isIn(callId: "c") }
  }

  @Test("our other device in the room keeps nobody from the lower call, and no end is told over it")
  func movesPastOurDevice() async {
    lists.withLock { $0.siblings = ["did:me-other"] }
    let (manager, media) = manager(blockConnect: false, joinable: Self.videoCall)
    _ = await manager.start(groupId: "g", video: false, warned: false)
    await waitUntil { log.withLock { $0.contains("oweStart") } }
    guard let secret = ourSecret.withLock({ $0 }) else {
      Issue.record("Our call was not stored")
      return
    }
    let sibling = GroupCallPid.make(secret: secret, groupDid: "did:me-other")
    await say([.peers([Self.snapshot(sibling)]), .peerPresent(sibling)], in: media)
    peeks.withLock { $0 = [Self.someoneIn] }

    await tell([Self.videoCall.under(Self.lowest)])

    await waitUntil { await manager.isIn(callId: Self.lowest) }
    #expect(log.withLock { !$0.contains("oweEnd") })
    await manager.hangUp()
  }

  private static let siblingPid = GroupCallPid.make(
    secret: videoCall.secret!, groupDid: "did:me-other")

  @Test("under a mailbox DID a start and a join ask the IP question, at every level")
  func mailboxAsks() async {
    let (manager, _) = manager(blockConnect: false, joinable: Self.videoCall)
    isOnMailbox.withLock { $0 = true }

    #expect(await manager.start(groupId: "g", video: false, warned: false) == .needsIpWarning)
    #expect(await manager.join(callId: "c", warned: false) == .needsIpWarning)
    #expect(await manager.join(callId: "c", warned: true) == .started(callId: "c"))
    // The word given holds through a change of route
    await manager.routeChanged()
    #expect(await manager.isInCall)
    await manager.hangUp()
  }

  @Test("pairs made in the room stay held while a call is on and are released after it")
  func holdsPairs() async {
    let (manager, _) = manager(blockConnect: false)

    _ = await manager.start(groupId: "g", video: false, warned: false)
    #expect(pairs.withLock { $0 } == ["keep"])

    await manager.hangUp()
    await waitUntil { pairs.withLock { $0.last == "release" } }
  }

  struct Loss: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var devices = ["did:a2": "did:a"]
    var key = 1
  }

  static let losses: [Loss] = [
    Loss(testDescription: "the device left its member's list", devices: [:]),
    Loss(testDescription: "the root has a new identity key", key: 2),
  ]

  @Test("a seat that left the list or whose root was rekeyed leaves the screen", arguments: losses)
  func seatGoes(row: Loss) async {
    lists.withLock { $0.devices = ["did:a2": "did:a"] }
    let (manager, media) = manager(blockConnect: false, joinable: Self.videoCall)
    _ = await manager.join(callId: "c", warned: false)
    let pid = GroupCallPid.make(secret: Self.videoCall.secret!, groupDid: "did:a2")
    identities.send(["did:a": Data([1])])
    await waitUntil { identities.isHandled }
    await say(
      [
        .peers([Self.snapshot(pid)]), .peerPresent(pid),
        Self.proof(
          of: pid, root: "did:a", to: media.ownPid.withLock { $0 }),
      ], in: media)
    await waitUntil { await shown(by: manager) == [pid] }

    lists.withLock { $0.devices = row.devices }
    identities.send(["did:a": Data([UInt8(row.key)])])

    await waitUntil { await shown(by: manager).isEmpty }
    await manager.hangUp()
  }

  private func shown(by manager: GroupCallManager) async -> [String] {
    await manager.observe().first { _ in true }?.participants.map(\.pid) ?? []
  }

  @Test("a call that is on refuses the next, and a join without a room by its deadline is given up")
  func joinWindow() async {
    let (manager, _) = manager(blockConnect: true, joinable: Self.videoCall)
    let joining = Task { await manager.join(callId: "c", warned: false) }
    for await _ in connectEntered.stream { break }

    #expect(await manager.start(groupId: "g", video: false, warned: false) == .failed(.busy))
    await endWait(of: 30_000)
    await waitUntil { log.withLock { $0.contains("hold false") } }

    #expect(await !manager.isInCall)
    #expect(await manager.observe().first { _ in true }?.failure == .unavailable)
    #expect(log.withLock { !$0.contains("oweEnd") })
    connectRelease.continuation.yield()
    _ = await joining.value
  }

  @Test("a second start while the first is still being prepared is refused")
  func secondStartWhileTheFirstOpens() async {
    let (manager, _) = manager(blockConnect: false)
    holdsContext.withLock { $0 = true }
    let first = Task { await manager.start(groupId: "g", video: false, warned: false) }
    await waitUntil { log.withLock { $0.contains("context") } }

    #expect(await manager.isInCall)
    let second = Task { await manager.start(groupId: "g", video: false, warned: false) }
    await drain()
    contextRelease.continuation.finish()

    #expect(await second.value == .failed(.busy))
    #expect(await first.value.callId != nil)
    #expect(log.withLock { $0.filter { $0 == "reportStarted" }.count } == 1)
    await manager.hangUp()
  }

  @Test("a second tap takes the place of a first that is still being prepared")
  func theLastTapWins() async {
    let (manager, _) = manager(blockConnect: false)
    holdsContext.withLock { $0 = true }
    let taps = OSAllocatedUnfairLock(initialState: 1)
    let first = Task {
      await manager.start(
        groupId: "g", video: false, warned: false, isWanted: { taps.withLock { $0 == 1 } })
    }
    await waitUntil { log.withLock { $0.contains("context") } }
    taps.withLock { $0 = 2 }
    let second = Task {
      await manager.start(
        groupId: "h", video: false, warned: false, isWanted: { taps.withLock { $0 == 2 } })
    }
    await drain()
    contextRelease.continuation.finish()

    #expect(await first.value == .replaced)
    #expect(await second.value.callId != nil)
    #expect(await manager.engagedCall(groupId: "h") != nil)
    #expect(log.withLock { $0.filter { $0 == "reportStarted" }.count } == 1)
    await manager.hangUp()
  }

  struct FailedTry: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var answer: Result<GroupCallJoinReply, GroupCallJoinRouteError> = .success(
      GroupCallJoinReply(status: 200, body: Data(grantBody.utf8)))
    var deadRooms = 0
    /// What one try leaves behind.
    var room: [String] = ["disconnect"]
    /// The waits before the tries after the first.
    var waits: [Int64] = [1_000, 2_000, 3_000, 3_000]
  }

  static let failedTries: [FailedTry] = [
    FailedTry(testDescription: "no answer", answer: .failure(.badResponse)),
    FailedTry(
      testDescription: "a 503", answer: .success(GroupCallJoinReply(status: 503, body: Data()))),
    FailedTry(
      testDescription: "the room does not come up", deadRooms: 100,
      room: ["connect", "disconnect"],
      waits: [1_000, 2_000, 3_000]),
  ]

  @Test(
    "a join that got no place is tried again under a new pseudonym, its room closed first, until the window ends or four places led to no room",
    arguments: failedTries)
  func triesAgain(row: FailedTry) async {
    let (manager, _) = manager(
      blockConnect: false, joinable: Self.videoCall, joinAnswers: row.answer)
    deadRooms.withLock { $0 = row.deadRooms }
    let joining = Task { await manager.join(callId: "c", warned: false) }

    var expected: [Int64] = [30_000]
    for wait in row.waits {
      expected.append(wait)
      await waitUntil { begun == expected }
      #expect(begun == expected)
      #expect(await manager.observe().first { _ in true }?.phase == .joining)
      let tries = expected.count - 1
      await waitUntil { log.withLock { $0.filter { $0 == "disconnect" }.count } == tries }
      #expect(
        log.withLock { $0.filter(["connect", "disconnect"].contains) }
          == (0..<tries).flatMap { _ in row.room })
      #expect(Set(pids.withLock { $0 }).count == tries)
      if tries < 4 { await endWait(of: wait) }
    }
    if row.waits.count == 4 { await endWait(of: 30_000) }
    _ = await joining.value

    #expect(await manager.observe().first { _ in true }?.failure == .unavailable)
    #expect(joinHits.withLock { $0 } == 4)
    await waitUntil { ended.withLock { !$0.isEmpty } }
    #expect(ended.withLock { $0.count } == 1)
  }

  @Test(
    "the spare host is asked after two requests of one call without an answer, not for one that never left"
  )
  func countsItsOwnRequests() async {
    let asked = OSAllocatedUnfairLock(initialState: [Int]())
    let (manager, _) = manager(
      blockConnect: false, joinable: Self.videoCall,
      onion: ScriptedRoute(
        reply: .failure(.badResponse), hits: joinHits, hosts: 2, asked: asked,
        failures: OSAllocatedUnfairLock(initialState: [.torNotReady])))
    isTor.withLock { $0 = true }
    await manager.holdRoute(of: Self.videoCall)

    for hosts in [[0, 0, 0, 1], [0]] {
      asked.withLock { $0 = [] }
      waits.withLock { $0 = [] }
      let joining = Task { await manager.join(callId: "c", warned: true) }
      for wait: Int64 in [1_000, 2_000, 3_000].prefix(hosts.count - 1) { await endWait(of: wait) }
      await waitUntil { asked.withLock { $0.count } == hosts.count }
      await manager.hangUp()
      _ = await joining.value
      #expect(asked.withLock { $0 } == hosts)
    }
  }

  struct OldSeat: Sendable, CustomTestStringConvertible {
    let testDescription: String
    /// What the room says, with our pseudonym of the place before.
    let events: @Sendable (_ old: String) -> [GroupCallMediaEvent]
    let isEmpty: Bool
  }

  static let oldSeats: [OldSeat] = [
    OldSeat(testDescription: "alone", events: { [.peers([snapshot($0)])] }, isEmpty: true),
    OldSeat(
      testDescription: "with Ana", events: { [.peers([snapshot($0), peer])] }, isEmpty: false),
    OldSeat(
      testDescription: "after a break in which Ana left",
      events: { [.peers([snapshot($0), peer]), .reconnecting, .reconnected(present: [$0])] },
      isEmpty: true),
  ]

  private static func snapshot(_ pid: String) -> GroupCallPeerSnapshot {
    GroupCallPeerSnapshot(pid: pid, muted: false, camera: false, speaking: false)
  }

  @Test(
    "our own earlier place in the room is nobody: we wait for someone, and tell the end",
    arguments: oldSeats)
  func ownOldSeat(row: OldSeat) async {
    let (manager, _) = manager(blockConnect: false, joinable: Self.videoCall)
    deadRooms.withLock { $0 = 1 }
    let joining = Task { await manager.join(callId: "c", warned: false) }
    await endWait(of: 1_000)
    _ = await joining.value
    let old = pids.withLock { $0[0] }

    await say(row.events(old), in: made.withLock { $0[1] })

    let shown = await manager.observe().first { _ in true }
    #expect(shown?.participants.contains { $0.pid == old } == false)
    await manager.hangUp()
    await waitUntil { log.withLock { $0.contains("hold false") } }
    #expect(log.withLock { $0.contains("oweEnd") } == row.isEmpty)
    await drain()
    #expect(begun(GroupCallLimits.emptyRoomJoinMs) == (row.events(old).count > 1 ? 2 : 1))
  }

  @Test("a join hung up while it was prepared does not begin, and ends the ring it took")
  func hungUpBeforeItBegan() async {
    let uuid = UUID()
    let (manager, _) = manager(blockConnect: false, joinable: Self.videoCall, ringing: uuid)

    let joined = await manager.join(callId: "c", warned: false, isWanted: { false })
    let started = await manager.start(
      groupId: "g", video: false, warned: false, isWanted: { false })

    #expect(joined == .replaced && started == .replaced)
    #expect(await !manager.isInCall)
    #expect(joinHits.withLock { $0 } == 0)
    #expect(ended.withLock { $0 } == [uuid])
  }

  @Test("a room that comes up on the second try is the call's, and its start goes out once")
  func secondRoom() async {
    let (manager, _) = manager(blockConnect: false)
    deadRooms.withLock { $0 = 1 }
    let starting = Task { await manager.start(groupId: "g", video: false, warned: false) }

    await endWait(of: 1_000)
    _ = await starting.value

    #expect(await manager.observe().first { _ in true }?.phase == .active)
    let events = log.withLock { $0 }
    #expect(events.filter { $0 == "oweStart" }.count == 1)
    #expect(events.filter { $0 == "reportStarted" }.count == 1)
    await manager.hangUp()
  }

  @Test("every join that gets in is kept with its time, a rejoin too, and one that does not is not")
  func keepsEveryJoin() async {
    let (manager, _) = manager(blockConnect: false, joinable: Self.videoCall)
    var joins: [String] { log.withLock { $0.filter { $0.hasPrefix("joined ") } } }

    clock.withLock { $0 = Self.now + 5 }
    _ = await manager.join(callId: "c", warned: false)
    await waitUntil { await manager.observe().first { _ in true }?.phase == .active }
    #expect(joins == ["joined c 5"])

    await manager.hangUp()
    await waitUntil { await !manager.isInCall }
    clock.withLock { $0 = Self.now + 9 }
    _ = await manager.join(callId: "c", warned: false)
    await waitUntil { joins.count == 2 }
    #expect(joins == ["joined c 5", "joined c 9"])
    await manager.hangUp()
  }

  @Test("a call that never got into its room is not kept as joined")
  func refusedJoinIsNotKept() async {
    let (manager, _) = manager(
      blockConnect: false, joinable: Self.videoCall,
      joinAnswers: .success(GroupCallJoinReply(status: 404, body: Data())))

    _ = await manager.join(callId: "c", warned: false)

    #expect(await manager.observe().first { _ in true }?.failure == .gone)
    #expect(log.withLock { !$0.contains { $0.hasPrefix("joined ") } })
  }

  @Test(
    "a refusal ends a join at once",
    arguments: [(404, GroupCallFailure.gone), (429, GroupCallFailure.rateLimited)])
  func refusedJoin(status: Int, failure: GroupCallFailure) async {
    let (manager, _) = manager(
      blockConnect: false, joinable: Self.videoCall,
      joinAnswers: .success(GroupCallJoinReply(status: status, body: Data())))

    _ = await manager.join(callId: "c", warned: false)

    #expect(await manager.observe().first { _ in true }?.failure == failure)
    #expect(joinHits.withLock { $0 } == 1)
  }

  @Test("a hang-up between two tries ends the join, and no other try is made")
  func hangUpBetweenTries() async {
    let (manager, _) = manager(
      blockConnect: false, joinable: Self.videoCall, joinAnswers: .failure(.badResponse))
    let joining = Task { await manager.join(callId: "c", warned: false) }
    await waitUntil { begun(1_000) > 0 }

    await manager.hangUp()
    _ = await joining.value

    #expect(await manager.observe().first { _ in true }?.failure == nil)
    #expect(await !manager.isInCall)
    #expect(joinHits.withLock { $0 } == 1)
  }

  struct EmptyRoom: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let origin: GroupCallOrigin
    let afterMs: Int64
    var isOnSystem = true
    var startsNew = false
  }

  static let emptyRooms: [EmptyRoom] = [
    EmptyRoom(
      testDescription: "call button", origin: .callButton(video: true), afterMs: 8_000,
      startsNew: true),
    EmptyRoom(
      testDescription: "call button, hung up on the system meanwhile",
      origin: .callButton(video: true), afterMs: 8_000, isOnSystem: false),
    EmptyRoom(testDescription: "strip", origin: .strip, afterMs: 20_000),
    EmptyRoom(
      testDescription: "ring", origin: .ring(GroupCallRingAnswer(system: UUID())), afterMs: 20_000),
  ]

  @Test(
    "a joined call nobody is in ends for the group, and becomes a new one under the same system call only for a tap on a call button",
    arguments: emptyRooms)
  func emptyRoom(row: EmptyRoom) async {
    let (manager, _) = manager(blockConnect: false, joinable: Self.videoCall)
    isOnSystem.withLock { $0 = row.isOnSystem }
    _ = await manager.join(callId: "c", warned: false, from: row.origin)
    await manager.setMuted(true)
    // The join's own, then the two that begin with the connection
    await waitUntil { begun.count == 3 }
    #expect(begun.sorted() == [row.afterMs, 30_000, 30_000])

    await endWait(of: row.afterMs)
    await waitUntil { log.withLock { $0.contains(row.startsNew ? "oweStart" : "hold false") } }
    await waitUntil { log.withLock { $0.contains("oweEnd") } }

    #expect(log.withLock { $0.contains("oweStart") } == row.startsNew)
    #expect(await manager.isInCall == row.startsNew)
    #expect(ended.withLock { $0.count } == (row.startsNew ? 0 : 1))
    guard row.startsNew else {
      #expect(await manager.observe().first { _ in true }?.failure == .gone)
      return
    }
    #expect(await !manager.isIn(callId: "c"))
    #expect(await manager.controls == GroupCallControls(muted: true, camera: true))
    #expect(log.withLock { $0.filter { $0 == "reportStarted" }.count } == 1)
    // Ours now, so it waits for the others without end
    await waitUntil { begun.count == 5 }
    #expect(begun.sorted() == [5_000, 8_000, 30_000, 30_000, 30_000])
    await manager.hangUp()
    #expect(ended.withLock { $0.count } == 1)
  }

  @Test("a joiner waits anew after a stranger left, and stays once a member was in the room")
  func someoneInTheRoom() async {
    let (manager, media) = manager(blockConnect: false, joinable: Self.videoCall)
    _ = await manager.join(callId: "c", warned: false, from: .strip)
    // Who leaves without a proof may be all that was left of a call that is over
    await say([.peers([Self.peer]), .peers([])], in: media)
    await waitUntil { begun(20_000) == 2 }
    await say([.reconnecting, .reconnected(present: [])], in: media)
    await waitUntil { begun(20_000) == 3 }

    await say(
      [
        .peers([Self.peer]), .peerJoined(Self.ana),
        Self.proof(to: media.ownPid.withLock { $0 }),
      ], in: media)
    await waitUntil { await manager.isWithOthers(callId: "c") }
    await say([.peers([])], in: media)
    await endWait(of: 20_000)
    await drain()

    #expect(await manager.isInCall)
    #expect(begun(20_000) == 3)
    await manager.hangUp()
  }

  struct Replacement: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let found: String?
    var aloneAgain = false
    var lowerStart: String?
    /// The calls started, and the call this device is in at the end.
    let starts: Int
    let endsIn: String?
  }

  static let lowest = "00000000-0000-4000-8000-000000000000"

  static let replacements: [Replacement] = [
    Replacement(testDescription: "none", found: nil, starts: 1, endsIn: "ours"),
    Replacement(testDescription: "N2 with n = 1", found: "n2", starts: 0, endsIn: "n2"),
    Replacement(
      testDescription: "joined N2 by replacement, alone 8 s", found: "n2", aloneAgain: true,
      starts: 0, endsIn: nil),
    Replacement(
      testDescription: "both people replace in the same second, no rows", found: nil,
      lowerStart: lowest, starts: 1, endsIn: lowest),
  ]

  @Test(
    "a tap that met nobody goes on once, to a call of the group that is on or to a new one",
    arguments: replacements)
  func replacement(row: Replacement) async {
    let (manager, _) = manager(blockConnect: false, joinable: Self.videoCall)
    found.withLock { $0 = row.found }
    _ = await manager.join(callId: "c", warned: false, from: .callButton(video: true))
    await manager.setMuted(true)
    await endWait(of: 8_000)
    await waitUntil { log.withLock { $0.contains("look without c") } }
    await waitUntil { await manager.observe().first { _ in true }?.phase == .active }
    #expect(await manager.controls == GroupCallControls(muted: true, camera: true))
    if let lower = row.lowerStart {
      peeks.withLock { $0 = [Self.someoneIn] }
      await tell([Self.videoCall.under(lower)])
      await waitUntil { await manager.isIn(callId: lower) }
    }
    if row.aloneAgain {
      await waitUntil { begun(8_000) == 2 }
      await endWait(of: 8_000)
      await waitUntil { await !manager.isInCall }
      #expect(await manager.observe().first { _ in true }?.failure == .gone)
    }

    #expect(log.withLock { $0.filter { $0 == "oweStart" }.count } == row.starts)
    #expect(log.withLock { $0.filter { $0.hasPrefix("look without") }.count } == 1)
    #expect(await manager.isInCall == (row.endsIn != nil))
    if let callId = row.endsIn, callId != "ours" { #expect(await manager.isIn(callId: callId)) }
    // The system call of the tap is the one that goes on
    let reported = row.lowerStart == nil ? 1 : 2
    #expect(log.withLock { $0.filter { $0 == "reportStarted" }.count } == reported)
    await manager.hangUp()
  }

  @Test("while another call is looked for the call connects, takes a mute, and ends with a hang-up")
  func duringTheLook() async {
    let (manager, _) = manager(blockConnect: false, joinable: Self.videoCall, blockLook: true)
    found.withLock { $0 = "n2" }
    _ = await manager.join(callId: "c", warned: false, from: .callButton(video: false))
    await endWait(of: 8_000)
    await waitUntil { log.withLock { $0.contains("look without c") } }

    #expect(await manager.observe().first { _ in true }?.phase == .joining)
    await manager.setMuted(true)
    #expect(await manager.controls?.muted == true)
    await manager.hangUp()
    await waitUntil { !ended.withLock { $0.isEmpty } }

    #expect(await !manager.isInCall)
    let state = await manager.observe().first { _ in true }
    #expect(state?.phase == .ended)
    #expect(state?.failure == nil)
    #expect(ended.withLock { $0.count } == 1)
    #expect(log.withLock { $0.filter { $0 == "connect" }.count } == 1)
  }

  @Test(
    "what is turned while the call that takes this one's place is prepared is how it begins",
    arguments: [nil, "n2"] as [String?])
  func turnedBetweenTheTwoCalls(other: String?) async {
    let (manager, _) = manager(blockConnect: false, joinable: Self.videoCall, blockLook: true)
    found.withLock { $0 = other }
    _ = await manager.join(callId: "c", warned: false, from: .callButton(video: false))
    await endWait(of: 8_000)
    await waitUntil { log.withLock { $0.contains("look without c") } }
    holdsContext.withLock { $0 = true }
    look.continuation.finish()
    await waitUntil { log.withLock { $0.contains("context") } }

    await manager.setMuted(true)
    await manager.setCamera(true)
    contextRelease.continuation.finish()
    await waitUntil { await manager.observe().first { _ in true }?.phase == .active }

    #expect(await manager.controls == GroupCallControls(muted: true, camera: true))
    await manager.hangUp()
  }

  struct ProofClock: Sendable, CustomTestStringConvertible {
    enum Step: Sendable {
      case media([GroupCallMediaEvent])
      case anaProves
      case told
      /// The wait of this many ms ends.
      case over(Int64)
    }
    enum Result: Sendable {
      case stays
      /// Left for a new call of the group, or with "This group call has ended".
      case leaves(hidden: Bool, tellsTheEnd: Bool)
    }
    let testDescription: String
    var origin: GroupCallOrigin? = .strip
    let steps: [Step]
    let result: Result
    /// The waits of 30 s begun: a join's own, and one for a proof at each connection.
    var waits = 2
  }

  static let proofClocks: [ProofClock] = {
    let silent = GroupCallPeerSnapshot(pid: "x", muted: false, camera: false, speaking: false)
    let other = GroupCallPeerSnapshot(pid: "y", muted: false, camera: false, speaking: false)
    let left = ProofClock.Result.leaves(hidden: true, tellsTheEnd: false)
    let button = GroupCallOrigin.callButton(video: false)
    return [
      ProofClock(
        testDescription: "a member proves at 4 s, leaves at 10 s",
        steps: [
          .media([.peers([peer]), .peerJoined(ana)]), .anaProves,
          .media([.peerLeft(ana), .peers([])]), .over(20_000), .over(30_000),
        ], result: .stays),
      ProofClock(
        testDescription: "one silent pid the whole time",
        steps: [.media([.peers([silent])]), .over(20_000), .over(30_000)], result: left),
      ProofClock(
        testDescription: "one silent pid the whole time, call button", origin: button,
        steps: [.media([.peers([silent])]), .over(8_000), .over(30_000)], result: left,
        // With the join of the new call
        waits: 3),
      ProofClock(
        testDescription: "silent pids that change every 15 s",
        steps: [
          .media([.peers([silent])]), .media([.peers([silent, other])]), .media([.peers([other])]),
          .over(20_000), .over(30_000),
        ], result: left),
      ProofClock(
        testDescription: "nobody at all", steps: [.over(20_000)],
        result: .leaves(hidden: false, tellsTheEnd: true)),
      ProofClock(
        testDescription: "silent pid leaves at 12 s, room empty",
        steps: [.media([.peers([silent])]), .media([.peers([])]), .over(20_000)],
        result: .leaves(hidden: false, tellsTheEnd: true)),
      ProofClock(
        testDescription: "silent pid leaves late, the room empty when the proof wait ends",
        steps: [.media([.peers([silent])]), .media([.peers([])]), .over(30_000)], result: left),
      ProofClock(
        testDescription: "reconnect at 25 s, silent pid still there",
        steps: [
          .media([.peers([silent]), .reconnecting]), .over(30_000),
          .media([.reconnected(present: ["x"])]), .over(30_000),
        ], result: left, waits: 3),
      ProofClock(
        testDescription: "starter with a silent pid", origin: nil,
        steps: [.media([.peers([silent])]), .over(30_000)], result: .stays, waits: 1),
      ProofClock(
        testDescription: "end received, only silent pids in the room",
        steps: [.media([.peers([silent])]), .told, .over(30_000)], result: left),
    ]
  }()

  @Test(
    "a joiner who has met no member 30 s after the connection leaves whoever is in the room, quietly",
    arguments: proofClocks)
  func proofClock(row: ProofClock) async {
    let (manager, media) = manager(blockConnect: false, joinable: Self.videoCall)
    if let origin = row.origin {
      _ = await manager.join(callId: "c", warned: false, from: origin)
    } else {
      _ = await manager.start(groupId: "g", video: false, warned: false)
    }
    await waitUntil { begun(30_000) == min(row.waits, 2) }
    for step in row.steps {
      switch step {
      case .media(let events): await say(events, in: media)
      case .anaProves:
        await say([Self.proof(to: media.ownPid.withLock { $0 })], in: media)
        await waitUntil { await manager.isWithOthers(callId: "c") }
      case .told: await tell([Self.ended("c")])
      case .over(let ms): await endWait(of: ms)
      }
      await drain()
    }

    await waitUntil { begun(30_000) >= row.waits }
    #expect(begun(30_000) == row.waits)
    guard case .leaves(let isHidden, let tellsTheEnd) = row.result else {
      #expect(await manager.isInCall)
      #expect(hidden.withLock { $0.isEmpty })
      await manager.hangUp()
      return
    }
    let startsNew = row.origin == .callButton(video: false)
    await waitUntil { await !manager.isIn(callId: "c") }
    if startsNew { await waitUntil { log.withLock { $0.contains("oweStart") } } }
    await waitUntil { log.withLock { $0.contains("hold false") } }
    #expect(await !manager.isIn(callId: "c"))
    #expect(await manager.isInCall == startsNew)
    #expect(hidden.withLock { $0 } == (isHidden ? ["c"] : []))
    #expect(log.withLock { $0.contains("end") && $0.contains("oweEnd") } == tellsTheEnd)
    if !startsNew { #expect(await manager.observe().first { _ in true }?.failure == .gone) }
    await manager.hangUp()
  }

  @Test(
    "an end is told only by one who leaves a room that is empty for certain",
    arguments: [
      ([], true),
      ([.peers([peer])], false),
      ([.peers([peer]), .peers([])], true),
      ([.peers([peer]), .reconnecting, .peers([])], false),
      ([.peers([peer]), .reconnecting, .reconnected(present: [])], true),
      ([.disconnected(failed: true)], false),
    ] as [([GroupCallMediaEvent], Bool)])
  func whoTellsTheEnd(events: [GroupCallMediaEvent], tells: Bool) async {
    let (manager, media) = manager(blockConnect: false, joinable: Self.videoCall)
    _ = await manager.join(callId: "c", warned: false)
    await say(events, in: media)

    await manager.hangUp()
    await waitUntil { log.withLock { $0.contains("hold false") } }

    #expect(log.withLock { $0.contains("oweEnd") } == tells)
  }

  @Test("a hang-up while joining announces neither a start nor an end")
  func hangUpBeforeConnect() async {
    let (manager, _) = manager(blockConnect: true)
    let starting = Task { await manager.start(groupId: "g", video: false, warned: false) }
    for await _ in connectEntered.stream { break }

    await manager.hangUp()
    // The next call need not wait for this one's connection to give up
    #expect(await !manager.isInCall)
    connectRelease.continuation.yield()
    _ = await starting.value

    let events = log.withLock { $0 }
    #expect(!events.contains("insert"))
    #expect(!events.contains("oweStart"))
    #expect(!events.contains("oweEnd"))
    // The room was made after the hang-up left
    #expect(events.last == "disconnect")
  }

  @Test("a hang-up ends the request for a place in the room, and the call is over with it")
  func hangUpDuringTheRequest() async {
    let (manager, _) = manager(blockConnect: false, joinTakes: .seconds(50))
    let starting = Task { await manager.start(groupId: "g", video: false, warned: false) }
    await waitUntil { joinHits.withLock { $0 } == 1 }

    await manager.hangUp()
    _ = await starting.value

    #expect(joinCancelled.withLock { $0 })
    #expect(log.withLock { $0.last } == "hold false")
  }

  @Test("a hang-up while the start is still being sent tells the group the end")
  func hangUpDuringTheStart() async {
    let (manager, _) = manager(blockConnect: false, blockFlush: true)
    let starting = Task { await manager.start(groupId: "g", video: false, warned: false) }
    await waitUntil { log.withLock { $0.contains("oweStart") } }

    let ending = Task { await manager.hangUp() }
    await waitUntil { log.withLock { $0.contains("oweEnd") } }

    #expect(log.withLock { $0.contains("oweEnd") })
    flushRelease.continuation.finish()
    _ = await starting.value
    await ending.value
  }

  struct ToldOver: Sendable, CustomTestStringConvertible {
    enum Step: Sendable {
      case media([GroupCallMediaEvent])
      case anaProves
      case told(String)
    }
    let testDescription: String
    var origin = GroupCallOrigin.strip
    let steps: [Step]
    let leaves: Bool
    var startsNew = false
  }

  static let toldOver: [ToldOver] = {
    let end = ToldOver.Step.told("c")
    let alone = ToldOver.Step.media([.peers([])])
    let anaCame = ToldOver.Step.media([.peers([peer]), .peerJoined(ana)])
    let button = GroupCallOrigin.callButton(video: false)
    let stranger = GroupCallPeerSnapshot(pid: "new", muted: false, camera: false, speaking: false)
    return [
      ToldOver(testDescription: "alone", steps: [alone, end], leaves: true),
      ToldOver(
        testDescription: "alone after a call button", origin: button, steps: [alone, end],
        leaves: true, startsNew: true),
      ToldOver(
        testDescription: "alone after a member left", origin: button,
        steps: [anaCame, .anaProves, .media([.peerLeft(ana), .peers([])]), end], leaves: true),
      ToldOver(testDescription: "another call", steps: [alone, .told("other")], leaves: false),
      ToldOver(testDescription: "someone not proven yet", steps: [anaCame, end], leaves: false),
      ToldOver(
        testDescription: "someone not proven yet, who then leaves",
        steps: [anaCame, end, .media([.peers([])])], leaves: true),
      ToldOver(
        testDescription: "someone who proves after it and leaves",
        steps: [anaCame, end, .anaProves, .media([.peerLeft(ana), .peers([])])], leaves: false),
      ToldOver(
        testDescription: "someone not on the roster", steps: [.media([.peers([stranger])]), end],
        leaves: false),
      ToldOver(
        testDescription: "not back yet", steps: [alone, .media([.reconnecting]), end],
        leaves: false),
      ToldOver(
        testDescription: "back alone",
        steps: [alone, .media([.reconnecting]), end, .media([.reconnected(present: [])])],
        leaves: true),
      ToldOver(
        testDescription: "back alone after a member was there",
        steps: [
          anaCame, .anaProves, .media([.reconnecting]), end, .media([.reconnected(present: [])]),
        ], leaves: true),
      ToldOver(
        testDescription: "back with others",
        steps: [alone, .media([.reconnecting]), end, .media([.reconnected(present: [ana])])],
        leaves: false),
      ToldOver(
        testDescription: "told before the room says who is in", steps: [end, alone], leaves: true),
    ]
  }()

  @Test(
    "a call the group was told is over is left once nobody is in its room, and nothing is announced",
    arguments: toldOver)
  func leavesWhatIsOver(row: ToldOver) async {
    let (manager, media) = manager(blockConnect: false, joinable: Self.videoCall)
    _ = await manager.join(callId: "c", warned: false, from: row.origin)
    for step in row.steps {
      switch step {
      case .media(let events): await say(events, in: media)
      case .anaProves:
        await say([Self.proof(to: media.ownPid.withLock { $0 })], in: media)
        await waitUntil { await manager.isWithOthers(callId: "c") }
      case .told(let callId): await tell([Self.ended(callId)])
      }
      await drain()
    }
    await waitUntil { await manager.isIn(callId: "c") != row.leaves }
    if row.startsNew { await waitUntil { log.withLock { $0.contains("oweStart") } } }
    if row.leaves {
      // By the call that left, and after a hand-over by the hand-over as well
      let releases = row.startsNew ? 2 : 1
      await waitUntil { log.withLock { $0.filter { $0 == "hold false" }.count } == releases }
    }

    #expect(await manager.isIn(callId: "c") != row.leaves)
    #expect(await manager.isInCall == (!row.leaves || row.startsNew))
    #expect(!log.withLock { $0.contains("oweEnd") })
    if row.leaves, !row.startsNew {
      #expect(await manager.observe().first { _ in true }?.failure == .gone)
    }
    await manager.hangUp()
  }

  private static let someoneIn = GroupCallJoinReply(status: 200, body: Data(#"{"n":1}"#.utf8))
  private static let empty = GroupCallJoinReply(status: 200, body: Data(#"{"n":0}"#.utf8))

  struct LowerStart: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let peeks: [GroupCallJoinReply]
    let yields: Bool
  }

  static let lowerStarts: [LowerStart] = {
    let unknown = GroupCallJoinReply(status: 503, body: Data())
    return [
      LowerStart(testDescription: "lower start, 1", peeks: [someoneIn], yields: true),
      LowerStart(testDescription: "lower start, 0, 0", peeks: [empty, empty], yields: false),
      LowerStart(testDescription: "lower start, 0, 1", peeks: [empty, someoneIn], yields: true),
      LowerStart(
        testDescription: "lower start, 0, unknown", peeks: [empty, unknown], yields: false),
      LowerStart(
        testDescription: "lower start, not_found",
        peeks: [GroupCallJoinReply(status: 404, body: Data(#"{"error":"not_found"}"#.utf8))],
        yields: false),
      LowerStart(
        testDescription: "lower start, unknown, unknown", peeks: [unknown, unknown], yields: true),
    ]
  }()

  @Test("a locked app starts and joins no call, a lock that came during the wait included")
  func nothingBeginsUnderALock() async {
    let (manager, _) = manager(blockConnect: false, joinable: Self.videoCall)
    isLocked.withLock { $0 = true }

    let started = await manager.start(groupId: "g", video: false, warned: false)
    let joined = await manager.join(callId: "c", warned: false)

    #expect(started == .failed(.unavailable))
    #expect(joined == .failed(.unavailable))
    #expect(await !manager.isInCall)
    #expect(joinHits.withLock { $0 } == 0)
  }

  @Test("a call that was joined moves to the lower one under a lock")
  func movesUnderALock() async {
    let (manager, _) = manager(blockConnect: false, joinable: Self.videoCall)
    _ = await manager.start(groupId: "g", video: false, warned: false)
    isLocked.withLock { $0 = true }
    peeks.withLock { $0 = [Self.someoneIn] }

    await tell([Self.videoCall.under(Self.lowest)])

    await waitUntil { await manager.isIn(callId: Self.lowest) }
    await manager.hangUp()
  }

  @Test("our young call gives way to a lower start whose room is not empty", arguments: lowerStarts)
  func lowerStart(row: LowerStart) async {
    let (manager, _) = manager(blockConnect: false, joinable: Self.videoCall)
    _ = await manager.start(groupId: "g", video: false, warned: false)
    let joined = joinHits.withLock { $0 }
    peeks.withLock { $0 = row.peeks }

    await tell([Self.videoCall.under(Self.lowest)])
    if row.peeks.count > 1 { await endWait(of: 4_000) }
    await waitUntil { peeks.withLock { $0.isEmpty } }
    if !row.yields {
      await drain()
      await tell([Self.videoCall.under(Self.lowest)])
      await drain()
      // Not asked for again
      #expect(joinHits.withLock { $0 } == joined)
    }
    await waitUntil { await manager.isIn(callId: Self.lowest) == row.yields }

    #expect(await manager.isIn(callId: Self.lowest) == row.yields)
    #expect(await manager.isInCall)
    await manager.hangUp()
  }

  @Test(
    "of two lower calls that are on the lowest is followed, also when the other answers first",
    arguments: [true, false])
  func twoLowerStarts(lowestIsOn: Bool) async throws {
    let middle = "00000000-0000-4000-8000-000000000001"
    let calls = [Self.lowest, middle].map { Self.videoCall.under($0) }
    let (manager, _) = manager(blockConnect: false, joinable: Self.videoCall)
    let ours = await manager.start(groupId: "g", video: false, warned: false)
    peeks.withLock { $0 = [Self.empty] }
    await tell([calls[0]])
    await waitUntil { begun(4_000) > 0 }

    peeks.withLock { $0 = [Self.someoneIn] }
    await tell(calls)
    await waitUntil { peeks.withLock { $0.isEmpty } }
    await drain()
    #expect(ours == .started(callId: try #require(await manager.engagedCall(groupId: "g")).callId))

    peeks.withLock { $0 = [lowestIsOn ? Self.someoneIn : Self.empty] }
    await endWait(of: 4_000)
    let followed = lowestIsOn ? Self.lowest : middle
    await waitUntil { await manager.isIn(callId: followed) }
    #expect(await manager.isIn(callId: followed))
    await manager.hangUp()
  }

  struct Other: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var id = lowest
    var isBefore = false
    /// When its row was stored, against the start of ours, by a clock that was turned meanwhile.
    var storedAfterMs: Int64 = 0
    var ourAgeMs: Int64 = 0
    let counts: Bool
  }

  static let others: [Other] = [
    Other(testDescription: "in the baseline", isBefore: true, counts: false),
    Other(
      testDescription: "arrives after, phone clock 5 min fast", storedAfterMs: 300_000,
      counts: true),
    Other(
      testDescription: "arrives after, phone clock 5 min slow", storedAfterMs: -300_000,
      counts: true),
    Other(testDescription: "arrives after, own call 16 s old", ourAgeMs: 16_000, counts: false),
    Other(
      testDescription: "arrives after, a higher id", id: "ffffffff-ffff-4fff-bfff-ffffffffffff",
      counts: false),
  ]

  @Test("our call gives way to a lower one that was not there when ours began", arguments: others)
  func simultaneousStart(row: Other) async {
    let (manager, _) = manager(blockConnect: false, joinable: Self.videoCall)
    let other = Self.videoCall.under(row.id, startedAt: Self.now + row.storedAfterMs)
    if row.isBefore { before.withLock { $0 = [other] } }
    _ = await manager.start(groupId: "g", video: false, warned: false)
    clock.withLock { $0 += row.ourAgeMs }
    peeks.withLock { $0 = [Self.someoneIn] }

    await tell([other])
    if row.counts {
      await waitUntil { await manager.isIn(callId: row.id) }
    } else {
      await drain()
    }

    #expect(await manager.isIn(callId: row.id) == row.counts)
    #expect(peeks.withLock { $0.isEmpty } == row.counts)
    #expect(await manager.isInCall)
    await manager.hangUp()
  }

  @Test(
    "a call goes on once the route is Tor only with its IP warning accepted",
    arguments: [true, false])
  func routeChanged(warned: Bool) async {
    let (manager, _) = manager(blockConnect: false)
    _ = await manager.start(groupId: "g", video: false, warned: warned)
    #expect(await manager.isInCall)

    isTor.withLock { $0 = true }
    await manager.routeChanged()

    #expect(await manager.isInCall == warned)
    await manager.hangUp()
  }

  @Test("an accepted IP warning is for the call it was shown for, not for the lower one")
  func warningStaysWithItsCall() async {
    let (manager, _) = manager(blockConnect: false, joinable: Self.videoCall)
    _ = await manager.start(groupId: "g", video: false, warned: true)
    #expect(await manager.isInCall)
    isTor.withLock { $0 = true }
    let lower = "00000000-0000-4000-8000-000000000000"

    await tell([Self.videoCall.under(lower)])
    await endWait(of: 4_000)
    // Asked whether it is on, then asked for by the join that the warning refuses
    await waitUntil { log.withLock { $0.filter { $0 == "lookup \(lower)" }.count } == 2 }
    await drain()

    #expect(log.withLock { $0.contains("lookup \(lower)") })
    #expect(await !manager.isInCall)
  }

  /// The row of a call that an end from the group has closed.
  private static func ended(_ callId: String) -> GroupCall {
    GroupCall(
      callId: callId, groupId: "g", starterDid: "did:a", secret: nil, video: false,
      startedAt: now, endedAt: now, own: false)
  }

  static let videoCall = GroupCall(
    callId: "c", groupId: "g", starterDid: "did:a",
    secret: GroupCallSecret(bytes: Data(repeating: 1, count: 32)), video: true, startedAt: now,
    endedAt: nil, own: false)

  @Test(
    "a join of a video call has the camera off, and goes on under the system call that rang",
    arguments: [true, false])
  func joinOfARing(rang: Bool) async {
    let (manager, _) = manager(blockConnect: false, joinable: Self.videoCall)
    let uuid = UUID()

    let entry = await manager.join(
      callId: "c", warned: false, from: rang ? .ring(GroupCallRingAnswer(system: uuid)) : .strip)

    #expect(entry == .started(callId: "c"))
    #expect(log.withLock { $0.contains("reportStarted") } == !rang)
    #expect(await manager.controls?.camera == false)
    if rang { await manager.systemEnded(uuid) } else { await manager.hangUp() }
    #expect(await !manager.isInCall)
    #expect(ended.withLock { $0.count } == 1)
    #expect(ended.withLock { $0 == [uuid] } == rang)
  }

  @Test("a call the system will not start ends as unavailable")
  func systemRefusesTheStart() async {
    let (manager, _) = manager(blockConnect: false)
    _ = await manager.start(groupId: "g", video: false, warned: false)
    #expect(await manager.isInCall)

    await manager.systemRefused(UUID())
    #expect(await manager.isInCall)
    let uuid = started.withLock { $0[0] }
    await manager.systemRefused(uuid)

    #expect(await !manager.isInCall)
    #expect(ended.withLock { $0 } == [uuid])
  }

  @Test("a join from the chat takes over the system call that rings, with the camera of its tap")
  func joinFromTheChatWhileItRings() async {
    let uuid = UUID()
    let (manager, _) = manager(blockConnect: false, joinable: Self.videoCall, ringing: uuid)

    _ = await manager.join(callId: "c", warned: false, from: .callButton(video: true))

    #expect(log.withLock { !$0.contains("reportStarted") })
    #expect(await manager.controls?.camera == true)
    await manager.hangUp()
    #expect(ended.withLock { $0 } == [uuid])
  }

  struct Hold: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var peers: [GroupCallPeerSnapshot] = []
    var flushHangs = false
    /// What the call does from its hang-up on, in order.
    let steps: [String]
  }

  static let holds: [Hold] = [
    Hold(
      testDescription: "hang up alone",
      steps: ["disconnect", "reportEnded", "end", "oweEnd", "flush", "hold false"]),
    Hold(
      testDescription: "hang up with others in the room", peers: [peer],
      steps: ["disconnect", "reportEnded", "hold false"]),
    Hold(
      testDescription: "flush hangs", flushHangs: true,
      steps: ["disconnect", "reportEnded", "end", "oweEnd", "flush", "hold false"]),
  ]

  @Test(
    "a call keeps the session open from its join until its end is stored and sent, for 5 s at most",
    arguments: holds)
  func holdsTheSession(row: Hold) async throws {
    let (manager, media) = manager(
      blockConnect: false, joinable: Self.videoCall, blockFlush: row.flushHangs)
    _ = await manager.join(callId: "c", warned: false)
    await say([.peers(row.peers)], in: media)
    #expect(log.withLock { $0.contains("hold true") && !$0.contains("hold false") })
    let joined = log.withLock { $0.count }

    let ending = Task { await manager.hangUp() }
    if row.flushHangs {
      await waitUntil { log.withLock { $0.last == "flush" } }
      #expect(log.withLock { !$0.contains("hold false") })
    } else {
      await ending.value
    }
    await endWait(of: 5_000)
    await waitUntil { log.withLock { $0.contains("hold false") } }
    flushRelease.continuation.finish()
    await ending.value

    #expect(log.withLock { Array($0[joined...]) } == row.steps)
  }

  @Test(
    "a call joined while the one before still leaves its room or tells its end is not touched by it",
    arguments: ["disconnect", "oweEnd"])
  func nextCallDuringTheEnd(at step: String) async {
    let (manager, media) = manager(
      blockConnect: false, joinable: Self.videoCall, blockFlush: step == "oweEnd",
      blockDisconnect: step == "disconnect")
    let uuid = UUID()
    _ = await manager.join(callId: "c", warned: false)
    let ending = Task { await manager.hangUp() }
    await waitUntil { log.withLock { $0.contains(step) } }

    _ = await manager.join(
      callId: "c", warned: false, from: .ring(GroupCallRingAnswer(system: uuid)))
    flushRelease.continuation.finish()
    disconnectRelease.continuation.finish()
    await ending.value
    #expect(await manager.isInCall)
    #expect(log.withLock { $0.filter { $0 == "disconnect" }.count } == 1)
    #expect(ended.withLock { $0.count == 1 && !$0.contains(uuid) })
    await manager.systemEnded(uuid)

    #expect(await !manager.isInCall)
    #expect(ended.withLock { $0.last } == uuid)
  }

  @Test(
    "an answered ring ended or muted on the system before its join took it stays so",
    arguments: [true, false])
  func actedOnBeforeTheJoin(ends: Bool) async {
    let (manager, _) = manager(blockConnect: false, joinable: Self.videoCall)
    let uuid = UUID()
    if ends { await manager.systemEnded(uuid) } else { await manager.systemMuted(uuid, true) }

    let entry = await manager.join(
      callId: "c", warned: false, from: .ring(GroupCallRingAnswer(system: uuid)))

    #expect(entry == (ends ? .replaced : .started(callId: "c")))
    #expect(await manager.controls?.muted == (ends ? nil : true))
    #expect(ended.withLock { $0.isEmpty })
    await manager.hangUp()
  }

  @Test("calls whose room is gone are ended, unless a call is on")
  func expiresCalls() async {
    let (manager, _) = manager(blockConnect: false)
    _ = await manager.start(groupId: "g", video: false, warned: false)
    await manager.expireCalls()
    #expect(!log.withLock { $0 }.contains { $0.hasPrefix("expire") })

    await manager.hangUp()
    await manager.expireCalls()
    #expect(log.withLock { $0 }.filter { $0.hasPrefix("expire") } == ["expire 43200000"])
  }

  @Test("our own removal from the group ends the call and announces nothing")
  func removedFromTheGroup() async {
    let (manager, _) = manager(blockConnect: false)
    _ = await manager.start(groupId: "g", video: false, warned: false)
    roster.continuation.yield([Self.mailbox, "did:a"])

    roster.continuation.yield(["did:a"])
    await waitUntil { log.withLock { $0.contains("hold false") } }

    #expect(await !manager.isInCall)
    #expect(!log.withLock { $0 }.contains("oweEnd"))
    #expect(log.withLock { $0 }.contains("reportEnded"))
  }
}

extension GroupCall {
  /// The same call under another id.
  fileprivate func under(_ callId: String, startedAt: Int64? = nil) -> GroupCall {
    GroupCall(
      callId: callId, groupId: groupId, starterDid: starterDid, secret: secret, video: video,
      startedAt: startedAt ?? self.startedAt, endedAt: nil, own: false)
  }
}

extension GroupCallManager {
  /// The controls of the call in progress.
  fileprivate var controls: GroupCallControls? {
    get async { isInCall ? await observe().first { _ in true }?.controls : nil }
  }
}

extension GroupCallEntry {
  fileprivate var callId: String? {
    if case .started(let id) = self { id } else { nil }
  }
}

/// What a test sends to the manager, and whether it has been dealt with: the loop that reads
/// asks for the next one, or lets go of the stream, only after its work on the one before.
final class Feed<Element: Sendable>: Sendable {
  private let queue = EventQueue<Element>(limit: 16)
  private let unhandled = OSAllocatedUnfairLock(initialState: 0)

  var isHandled: Bool { unhandled.withLock { $0 == 0 } }

  func send(_ element: Element) {
    unhandled.withLock { $0 += 1 }
    queue.send(element)
  }

  func read() -> AsyncStream<Element> {
    let (source, held) = (queue.read(), Held(unhandled))
    return AsyncStream(unfolding: {
      held.release()
      for await element in source {
        held.take()
        return element
      }
      return nil
    })
  }

  private final class Held: Sendable {
    private let isHeld = OSAllocatedUnfairLock(initialState: false)
    private let unhandled: OSAllocatedUnfairLock<Int>

    init(_ unhandled: OSAllocatedUnfairLock<Int>) { self.unhandled = unhandled }

    func take() { isHeld.withLock { $0 = true } }

    func release() {
      let was = isHeld.withLock { held in
        defer { held = false }
        return held
      }
      if was { unhandled.withLock { $0 -= 1 } }
    }

    deinit { release() }
  }
}

final class StubMedia: GroupCallMedia, @unchecked Sendable {
  let feed = Feed<GroupCallMediaEvent>()
  var events: AsyncStream<GroupCallMediaEvent> { feed.read() }
  private let log: OSAllocatedUnfairLock<[String]>
  private let entered: AsyncStream<Void>.Continuation
  private let release: AsyncStream<Void>?
  private let disconnectRelease: AsyncStream<Void>?
  let ownPid = OSAllocatedUnfairLock(initialState: "")
  /// How many of the rooms to come do not connect.
  private let dead: OSAllocatedUnfairLock<Int>

  init(
    log: OSAllocatedUnfairLock<[String]>, entered: AsyncStream<Void>.Continuation,
    release: AsyncStream<Void>?, disconnectRelease: AsyncStream<Void>?,
    dead: OSAllocatedUnfairLock<Int>
  ) {
    self.dead = dead
    self.disconnectRelease = disconnectRelease
    self.log = log
    self.entered = entered
    self.release = release
  }

  func prepare(callId: String, pid: String) async { ownPid.withLock { $0 = pid } }
  func connect(grant: GroupCallJoinGrant) async throws {
    entered.yield()
    if let release { for await _ in release { break } }
    log.withLock { $0.append("connect") }
    let isDead = dead.withLock { dead in
      defer { dead = max(dead - 1, 0) }
      return dead > 0
    }
    if isDead { throw GroupCallJoinRouteError.badResponse }
  }
  func disconnect() async {
    log.withLock { $0.append("disconnect") }
    if let disconnectRelease { for await _ in disconnectRelease {} }
  }
  func setMicrophone(enabled: Bool) async {}
  func setCamera(enabled: Bool) async {}
  func flipCamera() async {}
  func send(_ payload: Data, to pid: String) async throws {}
  func makeOwnKey(at index: Int) async -> Data? { Data(repeating: 1, count: 32) }
  func ownKey(at index: Int) async -> Data? { Data(repeating: 1, count: 32) }
  func pendingOwnKey() async -> Data? { nil }
  func ratchetOwnKey() async -> (index: Int, key: Data)? { nil }
  func activateOwnKey(at index: Int) async {}
  func setKey(_ key: Data, of pid: String, at index: Int) async {}
  func dropKeys(of pid: String) async {}
  func setProven(_ pids: Set<String>) async {}
}

private struct IdentityChannel: GroupCallKeyChannel {
  let canSeal: OSAllocatedUnfairLock<Bool>
  func seal(_ plaintext: Data, for seatDid: String) async -> Data? {
    canSeal.withLock { $0 } ? plaintext : nil
  }
  func open(
    _ ciphertext: Data, from seatDid: String, accept: @escaping @Sendable (Data) -> Bool
  ) async -> Data? {
    accept(ciphertext) ? ciphertext : nil
  }
}

/// The seats of the device lists, as a test sets them.
struct StubSeats: GroupCallSeats {
  struct Lists: Sendable {
    /// The seats besides the members' roots, seat DID to root.
    var devices: [String: String] = [:]
    var siblings: Set<String> = []
    var ours: String?
    /// A linked device the group has no DID of yet.
    var hasNone = false
    /// No call is taken from our DID now.
    var refused = false
  }
  let lists: OSAllocatedUnfairLock<Lists>
  let feed: Feed<[String: Data]>

  func ours(root: String) async -> String? {
    lists.withLock { $0.hasNone || $0.refused ? nil : $0.ours ?? root }
  }
  func standing(root: String) async -> String? {
    lists.withLock { $0.hasNone ? nil : $0.ours ?? root }
  }
  func of(roots: [String]) async -> [String: String] {
    let devices = lists.withLock { $0.devices }.filter { roots.contains($0.value) }
    return Dictionary(uniqueKeysWithValues: roots.map { ($0, $0) }).merging(devices) { $1 }
  }
  func siblings(root: String, ours: String) async -> Set<String> { lists.withLock { $0.siblings } }
  func changes(ours: String) -> AsyncStream<[String: Data]> { feed.read() }
}

private struct StubStore: GroupCallStore {
  let log: OSAllocatedUnfairLock<[String]>
  /// What the watch of the call in progress sees.
  let rows: Feed<[GroupCall]>
  let joinable: GroupCall?
  let before: OSAllocatedUnfairLock<[GroupCall]>
  let ourSecret: OSAllocatedUnfairLock<GroupCallSecret?>

  func insertIfAbsent(_ call: GroupCall) async throws -> Bool {
    log.withLock { $0.append("insert") }
    ourSecret.withLock { $0 = call.secret }
    return true
  }
  func call(callId: String) async throws -> GroupCall? {
    log.withLock { $0.append("lookup \(callId)") }
    return joinable?.under(callId)
  }
  func live(groupId: String) async throws -> [GroupCall] { before.withLock { $0 } }
  func observeCalls(groupId: String) -> AsyncStream<[GroupCall]> { rows.read() }
  func markJoined(callId: String, at: Int64) async throws {
    log.withLock { $0.append("joined \(callId) \(at - 1_800_000_000_000)") }
  }
  func end(callId: String, at: Int64) async throws -> Bool {
    log.withLock { $0.append("end") }
    return true
  }
  func expire(startedBefore before: Int64, at: Int64) async throws {
    log.withLock { $0.append("expire \(at - before)") }
  }
}

private struct StubOutbox: GroupCallOutbox {
  let log: OSAllocatedUnfairLock<[String]>
  var release: AsyncStream<Void>?
  let startLeft: OSAllocatedUnfairLock<Bool>
  func groupStartLeft(_ callId: String) async -> Bool { startLeft.withLock { $0 } }
  func oweGroupCallStart(_ start: GroupCallStartBody) async throws {
    log.withLock { $0.append("oweStart") }
  }
  func oweGroupCallEnd(groupId: String, callId: String) async throws {
    log.withLock { $0.append("oweEnd") }
  }
  func flushGroupCalls() async {
    log.withLock { $0.append("flush") }
    if let release { for await _ in release {} }
  }
}

private struct StubSystem: GroupCallSystem {
  let log: OSAllocatedUnfairLock<[String]>
  let started: OSAllocatedUnfairLock<[UUID]>
  let ended: OSAllocatedUnfairLock<[UUID]>
  let isOnSystem: OSAllocatedUnfairLock<Bool>
  func isOn(uuid: UUID) async -> Bool { isOnSystem.withLock { $0 } }
  func reportStarted(uuid: UUID, hasVideo: Bool) async {
    started.withLock { $0.append(uuid) }
    log.withLock { $0.append("reportStarted") }
  }
  func reportConnected(uuid: UUID) async {}
  func reportEnded(uuid: UUID, failed: Bool) async {
    log.withLock { $0.append("reportEnded") }
    ended.withLock { $0.append(uuid) }
  }
}
