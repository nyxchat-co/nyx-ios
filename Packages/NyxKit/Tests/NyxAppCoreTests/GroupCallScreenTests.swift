import Foundation
import NyxCallProtocol
import NyxData
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxTestSupport
import SwiftUI
import Testing
import UIKit
import ViewInspector
import os

@testable import FeatureLock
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
    "the ring needs an unmuted chat, at most 8 members and a call under 45 s",
    arguments: [
      (8, false, 44_999, true),
      (9, false, 1_000, false),
      (8, true, 1_000, false),
      (8, false, 45_000, false),
    ] as [(Int, Bool, Int64, Bool)])
  func ringEntry(members: Int, silenced: Bool, age: Int64, rings: Bool) {
    let call = incoming(members: members, silenced: silenced, receivedAt: 100_000)
    #expect(GroupRings.rings(call, now: 100_000 + age) == rings)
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

  @Test("in the strip a second device shows its name alone and is still read out in full")
  func secondDeviceInTheStrip() throws {
    let participant = GroupCallParticipant(
      pid: "p", memberDid: "did:a", name: "Ana", muted: false, camera: false, speaking: false,
      otherDevice: true)
    let label = GroupCallTile.label(participant)
    let line = { (isInStrip: Bool) in
      try GroupCallTile(participant: participant, seed: "s", isInStrip: isInStrip)
        .inspect().find(GroupCallNameLine.self).actualView()
    }

    #expect(try line(true).text == "Ana")
    #expect(try line(true).spoken == label)
    #expect(try line(false).text == label)
    // Where the words beside the name alone do not fit, they give way too
    let narrow = UIHostingController(
      rootView: GroupCallNameLine(text: label, name: "Ana", style: NyxTypography.bodySmall)
    ).sizeThatFits(in: CGSize(width: 90, height: 100))
    // To the pixel the layout rounds to
    #expect(narrow.width < 91)
  }

  @Test("a second device of a member is told apart, and only its name can be shortened")
  func secondDevice() {
    let participant = GroupCallParticipant(
      pid: "p", memberDid: "did:a", name: "Ana", muted: false, camera: false, speaking: false,
      otherDevice: true)
    let label = GroupCallTile.label(participant)

    #expect(label == L10n.string(.gcallOtherDevice, "Ana"))
    #expect(label != "Ana")
    for text in [label, L10n.string(.gcallScreenOf, label)] {
      let parts = GroupCallNameLine.parts(text, name: "Ana")
      #expect(parts.name == "Ana")
      #expect(parts.before + parts.name + parts.after == text)
    }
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
    state.needsUpdate = GroupCallOutdated(memberDid: "did:a", name: "Ana")
    let model = GroupCallScreenModel(
      calls: RunningFacade(state: state), groupName: { _ in "Family" }, locked: locks,
      onNeedsSubscription: {})
    let observing = Task { await model.observe() }
    await waitUntil { model.title == "Family" }
    #expect(model.outdatedName == "Ana")

    lock.yield(true)
    await waitUntil { model.isLocked }
    #expect(model.title == nil && model.outdatedName == nil)
    #expect(model.isVisible && model.state.phase == .active)

    lock.yield(false)
    await waitUntil { model.title == "Family" }
    #expect(!model.isLocked)
    observing.cancel()
  }

  @Test("an answered ring asks the IP question once the session is back, and a refusal drops it")
  func ringAsksTheIpQuestion() async {
    let facade = RecordingFacade(entry: .needsIpWarning)
    let (locks, lock) = AsyncStream.makeStream(of: SessionLock.self)
    let answers = GroupCallAnswer.over(facade)
    let rings = GroupRings(
      ports: .fake(answered: { await answers.answered(callId: $0, system: $1) }))
    let model = GroupCallRingModel(rings: rings, answers: answers, locks: { locks })
    let observing = Task { await model.observe() }
    defer { observing.cancel() }
    await rings.started(incoming(members: 3, silenced: false, receivedAt: 100_000))
    await waitUntil { model.offer != nil }

    await model.join()
    await waitUntil { model.ipWarningCallId == "c" }
    lock.yield(.parked)
    await waitUntil { model.ipWarningCallId == nil }
    lock.yield(.open)
    await waitUntil { model.ipWarningCallId == "c" }
    await model.cancelIpWarning()
    await waitUntil { model.ipWarningCallId == nil }
    await model.confirmIpWarning(of: "c")

    #expect(facade.joins.count == 1)
  }

  @Test("an answered call that is not joined yet shows as connecting in the open app, and hangs up")
  func answeredShowsConnecting() async {
    let (locks, lock) = AsyncStream.makeStream(of: Bool.self)
    let hungUp = OSAllocatedUnfairLock<UUID?>(initialState: nil)
    let answers = GroupCallAnswer(
      ports: GroupCallAnswer.Ports(
        join: { callId, _, _ in .started(callId: callId) }, isLive: { _ in true },
        isLocked: { false },
        end: { _, _ in }, hangUp: { uuid in hungUp.withLock { $0 = uuid } }, leavesTor: { true },
        isAppActive: { true }, showConfirmNeeded: { _ in }, nowMs: { 0 }))
    let model = GroupCallScreenModel(
      calls: RecordingFacade(entry: .needsIpWarning), locked: locks, answers: answers,
      onNeedsSubscription: {})
    let observing = Task { await model.observe() }
    defer { observing.cancel() }
    let ring = UUID()

    await answers.waits(callId: "c", system: ring, isWarned: true)
    await waitUntil { model.isConnecting }
    #expect(model.status(at: .now) == L10n.string(.callConnecting))
    lock.yield(true)
    await waitUntil { !model.isConnecting }
    lock.yield(false)
    await waitUntil { model.isConnecting }
    model.hangUp()
    await waitUntil { hungUp.withLock { $0 } == ring }
    await answers.waitIsOver(system: ring)
    await waitUntil { !model.isConnecting }

    #expect(hungUp.withLock { $0 } == ring)
    #expect(!model.isConnecting && !model.isVisible)
  }

  struct ReturnRow: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var isOutside = true
    var waits = false
    var answers = true
    var connects = true
    var isInFront = true
    var locks = false
    var endsAway = false
    var opens = false
  }

  @Test(
    "the group's chat follows a call that was answered from outside the app and joined",
    arguments: [
      ReturnRow(testDescription: "joined", opens: true),
      ReturnRow(testDescription: "answered before the call was read", waits: true, opens: true),
      ReturnRow(testDescription: "answered in the open app", isOutside: false),
      ReturnRow(testDescription: "not answered here", answers: false),
      ReturnRow(testDescription: "never connected", connects: false),
      ReturnRow(testDescription: "the app is not in front", isInFront: false),
      ReturnRow(testDescription: "the app locked during it", locks: true, opens: true),
      ReturnRow(testDescription: "ended away, before the lock", isInFront: false, endsAway: true),
      ReturnRow(
        testDescription: "ended away, after the lock", isInFront: false, locks: true,
        endsAway: true, opens: true),
    ])
  func chatAfterTheCall(row: ReturnRow) async {
    let (states, publish) = AsyncStream.makeStream(of: GroupCallState.self)
    let (locks, lock) = AsyncStream.makeStream(of: Bool.self)
    let joins = OSAllocatedUnfairLock(initialState: 0)
    let answers = GroupCallAnswer(
      ports: GroupCallAnswer.Ports(
        join: { callId, _, _ in
          joins.withLock { $0 += 1 }
          return .started(callId: callId)
        }, isLive: { _ in true }, isLocked: { false }, end: { _, _ in }, hangUp: { _ in },
        leavesTor: { false },
        isAppActive: { !row.isOutside }, isOnScreen: { !row.isOutside },
        showConfirmNeeded: { _ in },
        nowMs: { 0 }))
    var opened: [String] = []
    var isOver = false
    var onScreen = true
    let model = GroupCallScreenModel(
      calls: RunningFacade(states: states), locked: locks, answers: answers,
      isOnScreen: { onScreen }, isInFront: { row.isInFront },
      endedShown: { while !isOver { await Task.yield() } },
      onNeedsSubscription: {}, onReturn: { opened.append($0) })
    let observing = Task { await model.observe() }
    defer { observing.cancel() }

    if row.answers {
      let ring = UUID()
      if row.waits { await answers.waits(callId: "c", system: ring, isWarned: false) }
      await answers.answered(callId: "c", system: ring)
      await waitUntil { joins.withLock { $0 } == 1 }
    }
    if row.locks {
      lock.yield(true)
      await waitUntil { model.isLocked }
    }
    var state = GroupCallState(phase: row.connects ? .active : .joining, callId: "c")
    state.groupId = "g"
    publish.yield(state)
    await waitUntil { model.isVisible }
    state.phase = .ended
    onScreen = !row.endsAway
    publish.yield(state)
    await waitUntil { model.state.phase == .ended }
    if !row.endsAway { #expect(opened.isEmpty) }
    isOver = true
    await model.hideTask?.value

    #expect(opened == (row.opens ? ["g"] : []))
    let ended: CallVisibility = row.opens ? .returning("g") : .hidden
    #expect(model.visibility == ended)
  }

  @Test("the chat after a call opens over the chat list only", arguments: [true, false])
  func chatAfterTheCallStays(isElsewhere: Bool) async throws {
    let shell = AppShell(container: try ContainerHarness().container)
    shell.router.setStartDestination(Destinations.home)
    shell.start()
    if isElsewhere {
      shell.container.navigationHandler.send(ScreenNavigation.openChat("other"))
      await waitUntil { shell.router.stack?.entries.count == 2 }
    }

    shell.openChat(afterCallIn: "g")

    #expect(shell.notificationRouteHandler.takeChatRequest() == (isElsewhere ? nil : "g"))
    #expect(shell.notificationRouteHandler.tabRequest == (isElsewhere ? nil : .chats))
  }

  @Test("the chat after a call waits for the PIN of an app that locked during it")
  func chatAfterTheCallWaits() async throws {
    let harness = try ContainerHarness()
    try harness.makeDatabase()
    let manager = harness.container.authenticationStateManager
    let shell = AppShell(container: harness.container)
    shell.router.setStartDestination(Destinations.login)
    manager.setSetupCompletedState(true)
    harness.container.keyGate.load(.testKeys())
    try await manager.onLoginSuccess()
    #expect(manager.onLocked())

    shell.openChat(afterCallIn: "g")
    #expect(shell.notificationRouteHandler.takeChatRequest() == "g")
    await shell.openChat(afterCallWith: "a")
    #expect(shell.notificationRouteHandler.takeChatRequest() == "a")
  }

  @Test("the PIN of an answered call opens Nyx under it")
  func pinOfACall() async throws {
    let shell = AppShell(container: try ContainerHarness().container)
    shell.router.setStartDestination(Destinations.login)
    shell.start()

    shell.callPinViewModel().onUnlocked()

    await waitUntil { shell.router.stack?.routes == [Destinations.home] }
    #expect(shell.router.stack?.routes == [Destinations.home])
  }

  @Test("a call that ended shows its end once, and asks for a subscription once")
  func endShowsOnce() async {
    let (states, publish) = AsyncStream.makeStream(of: GroupCallState.self)
    var isOver = false
    var asked = 0
    let model = GroupCallScreenModel(
      calls: RunningFacade(states: states), endedShown: { while !isOver { await Task.yield() } },
      onNeedsSubscription: { asked += 1 })
    let observing = Task { await model.observe() }
    defer { observing.cancel() }
    var state = GroupCallState()
    state.phase = .joining
    publish.yield(state)
    state.phase = .ended
    state.failure = .needsSubscription
    for muted in [true, false] {
      state.controls.muted = muted
      publish.yield(state)
      await waitUntil { model.state == state }
      #expect(model.isVisible == muted)
      isOver = true
      await model.hideTask?.value
    }

    #expect(!model.isVisible)
    #expect(asked == 1)
  }

  @Test("the subscription screen opens over an open session only", arguments: [true, false])
  func subscriptionScreen(isUnlocked: Bool) async throws {
    let harness = try ContainerHarness()
    let shell = AppShell(container: harness.container)
    shell.router.setStartDestination(isUnlocked ? Destinations.home : Destinations.login)
    shell.start()
    if isUnlocked {
      harness.container.authenticationStateManager.setSetupCompletedState(true)
      harness.lifecycle.foreground()
      harness.container.keyGate.load(.testKeys())
      try harness.makeDatabase()
      try await harness.container.authenticationStateManager.onLoginSuccess()
    }

    await shell.container.openPaywall(.call).value
    shell.container.navigationHandler.send(ScreenNavigation.storage)
    await waitUntil { shell.router.stack?.current?.route == Destinations.storage }

    #expect(shell.router.stack?.entries.count == (isUnlocked ? 3 : 2))
  }

  enum Pick: Sendable { case answerOnTheSystem, joinInTheApp, joinInTheChat, decline }

  @Test(
    "the system call that rings becomes the call of the join, and nothing of the ring ends it",
    arguments: [Pick.answerOnTheSystem, .joinInTheApp, .joinInTheChat, .decline])
  func ringHandsItsCallOver(pick: Pick) async throws {
    let facade = RecordingFacade(entry: .started(callId: "c"))
    let rung = RingRecord()
    let answered = RingRecord()
    let ended = RingRecord()
    let answers = GroupCallAnswer.over(facade, end: ended.add)
    let box = OSAllocatedUnfairLock<GroupRings?>(initialState: nil)
    let rings = GroupRings(
      ports: .fake(
        report: { uuid, _ in
          rung.add(uuid)
          return true
        },
        answerSystem: { uuid in
          answered.add(uuid)
          // The system tells of the Answer it was asked for
          await box.withLock { $0 }?.systemEvent(.answer(uuid))
        },
        end: { uuid, _ in ended.add(uuid) },
        answered: { await answers.answered(callId: $0, system: $1) }))
    box.withLock { $0 = rings }
    rings.follow(
      starts: AsyncStream { $0.finish() }, ends: AsyncStream { $0.finish() },
      joins: facade.observeState())
    await rings.started(incoming(members: 3, silenced: false, receivedAt: 100_000))
    let uuid = try #require(rung.all.first)

    switch pick {
    case .answerOnTheSystem: await rings.systemEvent(.answer(uuid))
    case .joinInTheApp: await rings.join("c")
    case .joinInTheChat:
      let other = await rings.take("other")
      let taken = await rings.take("c")
      #expect(other == nil && taken == uuid)
    case .decline: await rings.systemEvent(.end(uuid, .unattributed))
    }
    let joinsHere = pick == .answerOnTheSystem || pick == .joinInTheApp
    await waitUntil { !joinsHere || !facade.joins.isEmpty }
    // The state the join published, which takes down a ring of the same call, goes by meanwhile
    try await Task.sleep(for: .milliseconds(50))

    #expect(await rings.currentOffer == nil)
    #expect(facade.joins == (joinsHere ? [uuid] : []))
    #expect(answered.all == (pick == .joinInTheApp ? [uuid] : []))
    #expect(ended.all.isEmpty)
  }

  @Test("a start rings with no view, and a view made later shows it")
  func ringsWithNoView() async throws {
    let starts = EventQueue<IncomingGroupCall>(limit: 8)
    let rings = GroupRings(ports: .fake())
    rings.follow(
      starts: starts.read(), ends: AsyncStream { $0.finish() },
      joins: AsyncStream { $0.finish() })
    starts.send(incoming(members: 3, silenced: false, receivedAt: 100_000))
    await rings.untilOffer(isUp: true)

    let model = GroupCallRingModel(
      rings: rings, answers: .over(RecordingFacade(entry: .failed(.gone))))
    let observing = Task { await model.observe() }
    defer { observing.cancel() }
    await waitUntil { model.offer != nil }

    #expect(model.offer?.callId == "c")
    await rings.dismiss("c")
  }

  @Test("a gcall-end that comes while the ring is reported ends it once the system has it")
  func endStopsTheRing() async {
    let stopped = RingRecord()
    let box = OSAllocatedUnfairLock<GroupRings?>(initialState: nil)
    let rings = GroupRings(
      ports: .fake(
        report: { _, _ in
          await box.withLock { $0 }?.callEnded("c")
          return true
        }, end: { uuid, _ in stopped.add(uuid) }))
    box.withLock { $0 = rings }

    await rings.started(incoming(members: 3, silenced: false, receivedAt: 100_000))

    #expect(await rings.currentOffer == nil)
    #expect(stopped.all.count == 1)
  }
}

/// A facade that notes the system call each join answers and shows the call as joining.
private final class RecordingFacade: GroupCallsFacade, @unchecked Sendable {
  private let lock = NSLock()
  private var recorded: [UUID?] = []
  private let entry: GroupCallEntry
  private let (states, publish) = AsyncStream.makeStream(of: GroupCallState.self)
  var joins: [UUID?] { lock.withLock { recorded } }

  init(entry: GroupCallEntry) {
    self.entry = entry
    if case .failed = entry { publish.finish() }
  }

  func observeState() -> AsyncStream<GroupCallState> { states }
  func observeJoinable(groupId: String) -> AsyncStream<GroupCall?> { AsyncStream { $0.finish() } }
  func observeCalls(groupId: String) -> AsyncStream<[GroupCall]> { AsyncStream { $0.finish() } }
  func start(groupId: String, video: Bool, warned: Bool) async -> GroupCallEntry {
    .failed(.unavailable)
  }
  func join(callId: String, warned: Bool, from origin: GroupCallOrigin) async -> GroupCallEntry {
    lock.withLock { recorded.append(origin.ring?.system) }
    if case .started = entry { publish.yield(GroupCallState(phase: .joining, callId: callId)) }
    return entry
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
  var all: [UUID] { lock.withLock { uuids } }
  @Sendable func add(_ uuid: UUID) { lock.withLock { uuids.append(uuid) } }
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
  func observeCalls(groupId: String) -> AsyncStream<[GroupCall]> { AsyncStream { $0.finish() } }
  func start(groupId: String, video: Bool, warned: Bool) async -> GroupCallEntry {
    .failed(.unavailable)
  }
  func join(callId: String, warned: Bool, from origin: GroupCallOrigin) async -> GroupCallEntry {
    .failed(.unavailable)
  }
  func hangUp() async {}
  func setMuted(_ muted: Bool) async {}
  func setCamera(_ on: Bool) async {}
  func flipCamera() async {}
}
