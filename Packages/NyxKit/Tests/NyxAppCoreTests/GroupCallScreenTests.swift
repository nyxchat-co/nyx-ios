import Foundation
import NyxCallProtocol
import NyxData
import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxTestSupport
import Testing

@testable import NyxAppCore

/// The entry rules of the in-app ring and the paging of the tiles.
@MainActor
struct GroupCallScreenTests {
  private func incoming(members: Int, silenced: Bool, receivedAt: Int64) -> IncomingGroupCall {
    IncomingGroupCall(
      call: GroupCall(
        callId: "c", groupId: "g", starterDid: "did:a", secret: nil, video: false,
        startedAt: receivedAt, endedAt: nil, own: false),
      memberCount: members, silenced: silenced, receivedAt: receivedAt)
  }

  @Test(
    "the ring needs the foreground, an unmuted chat, at most 8 members and a call under 45 s",
    arguments: [
      (8, false, 44_999, true, true),
      (9, false, 1_000, true, false),
      (8, true, 1_000, true, false),
      (8, false, 45_000, true, false),
      (8, false, 1_000, false, false),
    ] as [(Int, Bool, Int64, Bool, Bool)])
  func ringEntry(members: Int, silenced: Bool, age: Int64, foreground: Bool, rings: Bool) {
    let call = incoming(members: members, silenced: silenced, receivedAt: 100_000)
    #expect(
      GroupCallRingModel.rings(call, now: 100_000 + age, foreground: foreground) == rings)
  }

  @Test("tiles go six to a page")
  func paging() {
    let people = (0..<13).map {
      GroupCallParticipant(
        pid: "p\($0)", memberDid: "did:\($0)", name: "", muted: false,
        camera: false, speaking: false)
    }
    #expect(GroupCallScreenModel.pages(people).map(\.count) == [6, 6, 1])
    #expect(GroupCallScreenModel.pages([]).isEmpty)
  }

  @Test("our own tile comes first, named You, and a contact's tile is as in the member list")
  func ownTile() async {
    let other = GroupCallParticipant(
      pid: "p", memberDid: "did:b", name: "Ana", muted: false, camera: false,
      speaking: false)
    var state = GroupCallState()
    state.phase = .active
    state.groupId = "g"
    state.participants = [other]
    state.controls = GroupCallControls(muted: true, camera: true)
    let model = GroupCallScreenModel(
      calls: RunningFacade(state: state),
      members: { _ in
        AsyncThrowingStream { continuation in
          continuation.yield([
            GroupMember(
              name: "Ana", groupDid: "did:b", picture: .avatar(of: "chat", rev: 2),
              nickname: "Mum", avatarSeed: "chat")
          ])
        }
      },
      observeOwnPicture: { AsyncThrowingStream { $0.yield(.avatar(of: nil, rev: 4)) } },
      onNeedsSubscription: {})
    let observing = Task { await model.observe() }
    defer { observing.cancel() }
    await waitUntil { model.tiles.count == 2 && model.tiles.allSatisfy { $0.picture != nil } }
    let tiles = model.tiles
    #expect(tiles.map(\.pid) == [GroupCallScreenModel.ownPid, "p"])
    #expect(GroupCallTile.name(tiles[0]) == L10n.string(.gcallYou))
    #expect(tiles[0].muted && tiles[0].camera)
    // The initials come from the name shown, never from the DID or the pid, as on Android
    #expect(AvatarInitials.initials(for: GroupCallTile.name(tiles[0])) == "Y")
    #expect(AvatarInitials.initials(for: GroupCallTile.name(tiles[1])) == "M")
    #expect(tiles[1].picture == .avatar(of: "chat", rev: 2))
    #expect(tiles.map(model.seed) == [AvatarGradient.ownSeed, "chat"])
  }

  @Test("the speaker layout shows the chosen tile, else the loudest speaker, else the first other")
  func focusedTile() {
    func person(_ pid: String, speaking: Bool = false) -> GroupCallParticipant {
      GroupCallParticipant(
        pid: pid, memberDid: "did:\(pid)", name: pid, muted: false, camera: false,
        speaking: speaking)
    }
    let own = person(GroupCallScreenModel.ownPid)
    let tiles = [own, person("a"), person("b", speaking: true)]
    #expect(GroupCallScreenModel.focused(tiles, chosen: "a")?.pid == "a")
    #expect(GroupCallScreenModel.focused(tiles, chosen: nil)?.pid == "b")
    #expect(GroupCallScreenModel.focused(Array(tiles.prefix(2)), chosen: nil)?.pid == "a")
    #expect(GroupCallScreenModel.focused([own], chosen: nil)?.pid == own.pid)
  }

  @Test("the header counts the call's time in minutes and seconds")
  func elapsed() {
    #expect(GroupCallScreenModel.elapsed(0) == "00:00")
    #expect(GroupCallScreenModel.elapsed(75) == "01:15")
    #expect(GroupCallScreenModel.elapsed(3_661) == "61:01")
  }

  @Test("a tile of a member whose profile is not known shows the unknown label")
  func unknownName() {
    let nameless = GroupCallParticipant(
      pid: "p", memberDid: "did:a", name: "", muted: false, camera: false,
      speaking: false)
    let known = GroupCallParticipant(
      pid: "p", memberDid: "did:a", name: "Ana", muted: false, camera: false,
      speaking: false)
    #expect(GroupCallTile.name(nameless) != "")
    #expect(GroupCallTile.name(known) == "Ana")
  }

  @Test(
    "the ended screen of a group call is for a person who watches it end",
    arguments: [
      EndedRow(shows: true), EndedRow(watchedBefore: false, shows: false),
      EndedRow(isOnScreen: false, shows: false), EndedRow(leavesAfter: true, shows: false),
      EndedRow(isOnScreen: false, failure: .needsSubscription, shows: true),
    ])
  func endedScreen(row: EndedRow) async {
    let (states, publish) = AsyncStream.makeStream(of: GroupCallState.self)
    let model = GroupCallScreenModel(
      calls: RunningFacade(states: states), isOnScreen: { row.isOnScreen }, onNeedsSubscription: {})
    let observing = Task { await model.observe() }
    defer { observing.cancel() }
    var state = GroupCallState()
    if row.watchedBefore {
      state.phase = .active
      publish.yield(state)
      await waitUntil { model.isVisible }
    }
    state.phase = .ended
    state.failure = row.failure
    publish.yield(state)
    await waitUntil { model.state.phase == .ended }
    if row.leavesAfter { model.leftScreen() }

    #expect(model.isVisible == row.shows)
  }

  struct EndedRow: Sendable {
    var watchedBefore = true
    var isOnScreen = true
    var leavesAfter = false
    var failure: GroupCallFailure?
    let shows: Bool
  }

  @Test("while the app is locked the call goes on with no name, and the name is back after the PIN")
  func lockedNamesNobody() async {
    let (locks, lock) = AsyncStream.makeStream(of: Bool.self)
    var state = GroupCallState()
    state.phase = .active
    state.callId = "c"
    state.groupId = "g"
    let model = GroupCallScreenModel(
      calls: RunningFacade(state: state), groupName: { _ in "Family" }, locked: locks,
      onNeedsSubscription: {})
    let observing = Task { await model.observe() }
    await waitUntil { model.title == "Family" }

    lock.yield(true)
    await waitUntil { model.isLocked }
    #expect(model.title == nil)
    #expect(model.isVisible && model.state.phase == .active)

    lock.yield(false)
    await waitUntil { model.title == "Family" }
    #expect(!model.isLocked)
    observing.cancel()
  }

  @Test("a ring join under the IP warning asks first, then joins with the warning accepted")
  func ringJoinAsksTheIpWarning() async {
    let facade = RecordingFacade()
    let (stream, continuation) = AsyncStream.makeStream(of: IncomingGroupCall.self)
    let model = GroupCallRingModel(
      incoming: stream, facade: facade, groupName: { _ in "Family" }, isForeground: { true },
      inCall: { false }, nowMs: { 100_000 })
    continuation.yield(incoming(members: 3, silenced: false, receivedAt: 100_000))
    continuation.finish()
    await model.observe()

    let entry = await model.join()
    #expect(entry == .needsIpWarning)
    #expect(model.ipWarningCallId == "c")
    #expect(facade.joins == [false])

    await model.confirmIpWarning(of: "other")
    #expect(facade.joins == [false])

    await model.confirmIpWarning(of: "c")
    #expect(model.ipWarningCallId == nil)
    #expect(facade.joins == [false, true])
  }

  @Test(
    "a ring in front rings CallKit; its Answer joins and its Decline only takes the offer down",
    arguments: [true, false])
  func callKitRing(answered: Bool) async {
    let facade = RecordingFacade()
    let (stream, continuation) = AsyncStream.makeStream(of: IncomingGroupCall.self)
    let (events, system) = AsyncStream.makeStream(of: GroupCallRingSystem.Event.self)
    let rung = RingRecord()
    let model = GroupCallRingModel(
      incoming: stream, facade: facade, groupName: { _ in "Family" }, isForeground: { true },
      inCall: { false }, nowMs: { 100_000 },
      ringSystem: GroupCallRingSystem(
        report: { uuid, _ in
          rung.add(uuid)
          system.yield(answered ? .answered(uuid) : .ended(uuid))
          system.finish()
          return true
        }, end: { _ in }, events: events))
    continuation.yield(incoming(members: 3, silenced: false, receivedAt: 100_000))
    continuation.finish()
    await model.observe()
    // The join runs on a task of its own
    for _ in 0..<1_000 where answered && facade.joins.isEmpty { await Task.yield() }

    #expect(rung.count == 1)
    #expect(model.offer == nil)
    #expect(facade.joins == (answered ? [false] : []))
  }

  @Test("a gcall-end takes the ring of its call down")
  func endStopsTheRing() async {
    let (stream, continuation) = AsyncStream.makeStream(of: IncomingGroupCall.self)
    let (ended, ends) = AsyncStream.makeStream(of: String.self)
    let stopped = RingRecord()
    let model = GroupCallRingModel(
      incoming: stream, facade: RecordingFacade(), groupName: { _ in "Family" },
      isForeground: { true }, inCall: { false }, nowMs: { 100_000 },
      ringSystem: GroupCallRingSystem(
        report: { _, _ in
          ends.yield("c")
          ends.finish()
          return true
        }, end: { stopped.add($0) }, events: AsyncStream { $0.finish() }),
      ended: ended)
    continuation.yield(incoming(members: 3, silenced: false, receivedAt: 100_000))
    continuation.finish()
    await model.observe()
    // The ring's end is reported on a task of its own
    for _ in 0..<100 where stopped.count == 0 { await Task.yield() }

    #expect(model.offer == nil)
    #expect(stopped.count == 1)
  }

  @Test("refusing the IP warning drops the join")
  func refusedIpWarning() async {
    let facade = RecordingFacade()
    let (stream, continuation) = AsyncStream.makeStream(of: IncomingGroupCall.self)
    let model = GroupCallRingModel(
      incoming: stream, facade: facade, groupName: { _ in "Family" }, isForeground: { true },
      inCall: { false }, nowMs: { 100_000 })
    continuation.yield(incoming(members: 3, silenced: false, receivedAt: 100_000))
    continuation.finish()
    await model.observe()
    _ = await model.join()

    model.cancelIpWarning()
    await model.confirmIpWarning(of: "c")

    #expect(model.ipWarningCallId == nil)
    #expect(facade.joins == [false])
  }
}

/// A facade whose join asks for the IP warning until it is accepted.
private final class RecordingFacade: GroupCallsFacade, @unchecked Sendable {
  private let lock = NSLock()
  private var recorded: [Bool] = []
  var joins: [Bool] { lock.withLock { recorded } }

  func observeState() -> AsyncStream<GroupCallState> { AsyncStream { $0.finish() } }
  func observeJoinable(groupId: String) -> AsyncStream<GroupCall?> { AsyncStream { $0.finish() } }
  func start(groupId: String, video: Bool, warned: Bool) async -> GroupCallEntry {
    .failed(.unavailable)
  }
  func join(callId: String, warned: Bool) async -> GroupCallEntry {
    lock.withLock { recorded.append(warned) }
    return warned ? .started(callId: callId) : .needsIpWarning
  }
  func hangUp() async {}
  func setMuted(_ muted: Bool) async {}
  func setCamera(_ on: Bool) async {}
  func flipCamera() async {}
}

/// The CallKit rings a test saw.
private final class RingRecord: @unchecked Sendable {
  private let lock = NSLock()
  private var uuids: [UUID] = []
  var count: Int { lock.withLock { uuids.count } }
  func add(_ uuid: UUID) { lock.withLock { uuids.append(uuid) } }
}

/// A call that goes through the states a test publishes, or stays in one until the test ends.
private struct RunningFacade: GroupCallsFacade {
  let states: AsyncStream<GroupCallState>

  init(states: AsyncStream<GroupCallState>) { self.states = states }

  init(state: GroupCallState) {
    let (stream, continuation) = AsyncStream.makeStream(of: GroupCallState.self)
    continuation.yield(state)
    states = stream
  }

  func observeState() -> AsyncStream<GroupCallState> { states }
  func observeJoinable(groupId: String) -> AsyncStream<GroupCall?> { AsyncStream { $0.finish() } }
  func start(groupId: String, video: Bool, warned: Bool) async -> GroupCallEntry {
    .failed(.unavailable)
  }
  func join(callId: String, warned: Bool) async -> GroupCallEntry { .failed(.unavailable) }
  func hangUp() async {}
  func setMuted(_ muted: Bool) async {}
  func setCamera(_ on: Bool) async {}
  func flipCamera() async {}
}
