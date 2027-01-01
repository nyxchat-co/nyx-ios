import CallKit
import Foundation
import NyxData
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxLogicTestSupport
import NyxPay
import NyxPersistence
import NyxProtocol
import NyxPush
import NyxPushCore
import NyxSecurity
import NyxTestSupport
import Testing
import os

@testable import NyxAppCore
@testable import NyxCall
@testable import NyxCallProtocol
@testable import NyxGroupCall
@testable import NyxNavia
@testable import NyxNetwork

/// A group ring that wakes a closed app, through the app's own container: the app delegate's start
/// with no scene, the reported call answered before the PIN, and a mediator that delivers the ring
/// on the call lane ahead of a queue whose last message is the start. The socket, Navia's unpack
/// and the join are the test's; the inbound pipeline, its handlers and the database are the app's.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct ClosedAppGroupRingTests {
  private static let groupId = "group-1"
  private static let ourDid = "did:peer:2.EzOurGroupDid"
  private static let member = "did:peer:2.EzMemberGroupDid"

  private let mediator = ScriptedMediator()
  private let joined = OSAllocatedUnfairLock(initialState: [String]())

  @Test("an answered ring is joined after a cold start, and so is the next with the app behind")
  func joinsAfterAColdStart() async throws {
    try await anEarlierProcess()
    let harness = try ContainerHarness()
    let container = harness.container
    keepPreferencesInMemory(of: container)
    mediator.serve(container)
    _ = container.singles.value("callKitSystem") {
      CallKitSystem(
        provider: QuietProvider(configuration: CallKitSystem.configuration()),
        controller: QuietCallController())
    }
    answerJoins(in: container)
    container.authenticationStateManager.setSetupCompletedState(true)
    container.startProcess()
    container.startCalls()

    let first = UUID()
    // The wake of the start came just before the ring, and shows nothing more from then on
    harness.notificationCenter.delivered = [
      DeliveredNotification(identifier: "m", wakeAlert: .kinds([.chat]), date: Date())
    ]
    try await answeredRing(first, ringID: "1111111111111111", in: container)
    #expect(await waitUntil { harness.notificationCenter.delivered.isEmpty })
    try await unlock(harness)
    let firstCall = try await deliverRingAndStart(
      on: 0, ringID: "1111111111111111", in: container)
    #expect(await waitUntil { joined.withLock { $0 } == ["\(firstCall) \(first)"] })
    // The group's chat follows the call, though the app is on screen since the PIN
    for _ in 0..<100 where await !container.groupCallAnswer.wasJoinedFromOutside(firstCall) {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(await container.groupCallAnswer.wasJoinedFromOutside(firstCall))
    #expect(await waitUntil { mediator.acked.contains("start-\(firstCall)") })
    // The drained queue is what the wait for a start counts from
    #expect(await waitUntil { container.webSocketManager.idleQueueSteps != nil })

    // The phone is put away, which closes the session. The Keychain of a test host takes no ticket
    // that would bring it back, so it opens with the PIN again
    harness.lifecycle.background()
    harness.protectedData.change(available: false)
    try #require(await waitUntil { !container.authenticationStateManager.isAuthenticated })
    let second = UUID()
    try await answeredRing(second, ringID: "2222222222222222", in: container)
    harness.protectedData.change(available: true)
    try await unlock(harness)
    let secondCall = try await deliverRingAndStart(
      on: 1, ringID: "2222222222222222", in: container)

    #expect(
      await waitUntil {
        joined.withLock { $0 } == ["\(firstCall) \(first)", "\(secondCall) \(second)"]
      })
    #expect(await waitUntil { mediator.acked.contains("start-\(secondCall)") })
    try await end(harness)
  }

  @Test("a start the session reads rings with no scene")
  func startRingsWithNoScene() async throws {
    try await anEarlierProcess()
    let harness = try ContainerHarness()
    let container = harness.container
    mediator.serve(container)
    let provider = QuietProvider(configuration: CallKitSystem.configuration())
    _ = container.singles.value("callKitSystem") {
      CallKitSystem(provider: provider, controller: QuietCallController())
    }
    container.authenticationStateManager.setSetupCompletedState(true)
    container.startProcess()
    container.startCalls()

    try await unlock(harness)
    let socket = try await mediator.authenticate(0)
    deliverStart(UUID().uuidString.lowercased(), on: socket)

    #expect(await waitUntil { !provider.rings.withLock { $0 }.isEmpty })
    try await end(harness)
  }

  @Test("a declined group ring holds the app's session only while it is open")
  func declinedRingHoldsAnOpenSession() async throws {
    try await anEarlierProcess()
    let harness = try ContainerHarness()
    let container = harness.container
    keepPreferencesInMemory(of: container)
    mediator.serve(container)
    _ = container.singles.value("callKitSystem") {
      CallKitSystem(
        provider: QuietProvider(configuration: CallKitSystem.configuration()),
        controller: QuietCallController())
    }
    container.authenticationStateManager.setSetupCompletedState(true)
    container.startProcess()
    container.startCalls()
    try await unlock(harness)
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    await container.groupRings.started(
      IncomingGroupCall(
        call: GroupCall(
          callId: "c", groupId: Self.groupId, starterDid: Self.member, secret: nil, video: false,
          startedAt: now, endedAt: nil, own: false),
        memberCount: 3, silenced: false, receivedAt: now))
    await container.groupRings.dismiss("c")
    #expect(container.backupWorkHold.isActive)

    let manager = container.authenticationStateManager
    #expect(manager.onLocked(closeAfter: container.backupWorkHold))

    #expect(await waitUntil { !container.backupWorkHold.isActive })
    try #require(await waitUntil { !manager.isAuthenticated })
    try container.session().database.close()
  }

  @Test("a call is on a mailbox when this device's own DID of the chat is one")
  func mailboxSeat() async throws {
    try await anEarlierProcess()
    let harness = try ContainerHarness()
    let container = harness.container
    mediator.serve(container)
    // Navia over a store of the test's own: a registry that cannot be read answers "mailbox"
    let folder = TemporaryFolder("MailboxSeat")
    let navia = container.singles.value("naviaManager") {
      NaviaManager(
        keyGate: container.keyGate, mediatorOrigin: container.mediatorOrigin,
        storage: NaviaStorage(directory: folder.url))
    }
    container.authenticationStateManager.setSetupCompletedState(true)
    container.startProcess()
    try await unlock(harness)
    try await navia.initialize()
    let session = container.session()
    // The database of a test host outlives a run
    let (root, seat) = ("did:peer:2.EzRoot\(UUID())", "did:peer:2.EzSeat\(UUID())")
    try await session.deviceStore.putThisDevice(
      DeviceRecord(
        rootDid: root, deviceDid: seat, ik: Data(repeating: 1, count: 32), thisDevice: true))
    #expect(await !container.isCallOnMailbox(root: root))

    try await session.mailboxStore.insert(
      MailboxRecord(did: seat, wakeKey: Data(repeating: 2, count: 32)))

    #expect(await container.isCallOnMailbox(root: root))
    try await end(harness)
  }

  @Test("no word about a call leaves while the level changes or waits to, or is being raised")
  func wordsWaitForTheLevel() async throws {
    let container = try ContainerHarness().container
    keepPreferencesInMemory(of: container)
    // A change that waits in its turn: a lowering asks which device this is
    let (asked, answer) = AsyncStream.makeStream(of: Void.self)
    let levels = container.singles.value("setPrivacyLevel") {
      let levels = SetPrivacyLevelUseCase(
        routes: FakeMediatorRouteRepository(level: .tor), push: container.pushRegistrar)
      levels.setRole {
        for await _ in asked {}
        return .main
      }
      return levels
    }
    #expect(container.mediatorRouteRepository.chooseInitialLevel(.standard))
    let gate = container.callWordGate
    #expect(gate.isStandardSettled())

    let change = Task { await levels(.standard) }
    #expect(await waitUntil { levels.isSwitching })
    #expect(!gate.isStandardSettled())

    answer.finish()
    _ = await change.value
    #expect(gate.isStandardSettled())
    container.mediatorRouteStore.setRaisePending(true)
    #expect(!gate.isStandardSettled())
  }

  @Test("an answered one-to-one push ring ends the group ring that sounds")
  func answeredPushRingMissesTheGroupRing() async throws {
    let container = try ContainerHarness().container
    _ = container.singles.value("callKitSystem") {
      CallKitSystem(
        provider: QuietProvider(configuration: CallKitSystem.configuration()),
        controller: QuietCallController())
    }
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    await container.groupRings.started(
      IncomingGroupCall(
        call: GroupCall(
          callId: "c", groupId: Self.groupId, starterDid: Self.member, secret: nil, video: false,
          startedAt: now, endedAt: nil, own: false),
        memberCount: 3, silenced: false, receivedAt: now))
    let offered = await container.groupRings.currentOffer
    #expect(offered?.callId == "c")

    let ring = "7777777777777777"
    #expect(await container.pushRang(uuid: UUID(), ageMs: nil, id: ring))
    await container.callController.handle(.answerTapped)

    // Under the room's first peek, which would end the ring of an empty room by itself
    let deadline = ContinuousClock.now + .seconds(3)
    while await container.groupRings.currentOffer != nil, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    let left = await container.groupRings.currentOffer
    #expect(left == nil)
    await container.callController.handle(.ringCancelled(id: ring))
  }

  @Test("a connected session owes the group its ring key while the pay pass is not over")
  func ringKeyBesideThePayPass() async throws {
    try await anEarlierProcess()
    let harness = try ContainerHarness()
    let container = harness.container
    mediator.serve(container)
    container.authenticationStateManager.setSetupCompletedState(true)
    container.startProcess()
    let session = container.session()
    _ = session.singles.value("pay") {
      PayModule(
        store: PayStore(database: session.database), preferences: container.autoDownloadPreferences,
        controlClient: container.mediatorControlClient, tor: container.torController,
        torHttp: container.torHttp, onionHosts: .none, pinnedSession: container.pinnedSession,
        gate: container.clearnetGate, origin: container.mediatorOrigin, issuerURL: nil,
        bridges: container.torBridgeStore.current, devices: SilentPayDevices(),
        chats: PayActiveChats(
          conversations: session.conversationStore, messages: session.messageStore,
          members: session.groupMemberStore, devices: session.deviceStore))
    }
    try await unlock(harness)
    _ = try await mediator.authenticate(
      0,
      session:
        #"{"nonce":"n","features":["pay/1","push/1","call/2"],"pay":{"epoch":"2026-12","next_from":"2026-12-25"}}"#
    )

    let owed = MessageControlOutboxStore(database: session.database)
    let keysOwed = { try await owed.getAll().filter { $0.kind == "GCALL_RING_KEY" }.count }
    for _ in 0..<100 where try await keysOwed() != 2 {
      try await Task.sleep(for: .milliseconds(100))
    }
    #expect(try await keysOwed() == 2)
    let key = try #require(
      try await session.groupRingKeyStore.key(groupId: Self.groupId, did: Self.ourDid))
    let attributes = try await session.receiveDidAttributesReader.attributesFor(
      Self.ourDid, request: .changed)
    #expect(attributes?.groupVerifier == GroupCallRing.verifier(key: key, did: Self.ourDid))
    try await end(harness)
  }

  @Test("a ring opens the app for its Answer only while the session is closed or locked")
  func ringThatOpensTheApp() async throws {
    let harness = try ContainerHarness()
    let container = harness.container
    let provider = QuietProvider(configuration: CallKitSystem.configuration())
    _ = container.singles.value("callKitSystem") {
      CallKitSystem(
        provider: provider, controller: QuietCallController(),
        openingRingName: { L10n.string(.callIncomingCameraOff) })
    }
    container.authenticationStateManager.setSetupCompletedState(true)
    let push = { container.ringPushHandler.handle(payload: [:], ageMs: nil) {} }

    push()
    try await unlock(harness)
    #expect(await waitUntil { container.appLockObserver.isSessionUsable })
    push()
    try await end(harness)
    push()

    let opening = Ring(name: "Incoming call, camera off", hasVideo: true, handle: "Nyx")
    let plain = Ring(name: "Nyx", hasVideo: false, handle: "Nyx")
    #expect(provider.rings.withLock { $0 } == [opening, plain, opening])
    #expect(provider.configuration.supportsVideo)
  }

  @Test("the chat after a call opens unless it is hidden, or its contact is blocked or gone")
  func chatThatMayOpen() async throws {
    let harness = try ContainerHarness()
    let container = harness.container
    let shell = AppShell(container: container)
    container.authenticationStateManager.setSetupCompletedState(true)
    try await unlock(harness)
    shell.router.setStartDestination(Destinations.home)
    shell.start()
    for (id, hidden, blocked) in [
      ("open", false, false), ("hidden", true, false), ("blocked", false, true),
    ] {
      try await container.session().conversationStore.insertConversation(
        ConversationMapper.toEntity(
          Conversation(
            id: id, name: "Ana",
            participants: ["ours", "theirs"].map {
              // Not the group's DIDs: the suite shares one database
              Participant(
                userId: "did:peer:2.Ez\($0)-\(id)", displayName: "P", avatarUrl: nil,
                role: .member, joinedAt: 0, isCurrentUser: $0 == "ours")
            }, lastMessage: nil, unreadCount: 0, isPinned: false, createdAt: 0, updatedAt: 0,
            type: .direct, status: .active, avatarUrl: nil, isHidden: hidden, blocked: blocked)))
    }

    var opened: [String] = []
    for id in ["open", "hidden", "blocked", "gone"] {
      await shell.openChat(afterCallWith: id)
      if let chat = shell.notificationRouteHandler.takeChatRequest(),
        await shell.canOpenReminderChat(chat)
      {
        opened.append(chat)
      }
    }

    #expect(opened == ["open"])
    try await end(harness)
  }

  @Test("a logout or a wipe forgets what the call engine knows of its rings")
  func stoppingDeviceWorkForgetsRings() async throws {
    let harness = try ContainerHarness()
    let container = harness.container
    _ = container.singles.value("callKitSystem") {
      CallKitSystem(
        provider: QuietProvider(configuration: CallKitSystem.configuration()),
        controller: QuietCallController())
    }
    let ring = "3333333333333333"
    await container.callController.handle(.ringCancelled(id: ring))
    #expect(await !container.pushRang(uuid: UUID(), ageMs: nil, id: ring))

    #expect(await container.groupRings.claim("group-call"))

    await container.stopDeviceWork()

    #expect(await container.groupRings.claim("group-call"))
    #expect(await container.pushRang(uuid: UUID(), ageMs: nil, id: ring))
    // Its deadline would post a notice, which a test host cannot
    await container.callController.handle(.ringCancelled(id: ring))
  }

  @Test(
    "an answered ring its caller gave up gives way to the next push, which rings as its own call")
  func calledAgain() async throws {
    let harness = try ContainerHarness()
    let container = harness.container
    _ = container.singles.value("callKitSystem") {
      CallKitSystem(
        provider: QuietProvider(configuration: CallKitSystem.configuration()),
        controller: QuietCallController())
    }
    let (first, second) = ("4444444444444444", "5555555555555555")
    await container.callController.handle(.sessionUsable(true))
    #expect(await container.pushRang(uuid: UUID(), ageMs: nil, id: first))
    await container.callController.handle(.answerTapped)
    #expect(await container.callController.state.phase == .fetching)
    // As the extension records it, with no notification of it
    _ = try container.platform.pushStateStore.update { state in
      var next = state
      next.cancelledRings.append(
        RingMark(id: first, atMs: Int64(Date().timeIntervalSince1970 * 1000)))
      return next
    }

    #expect(await container.pushRang(uuid: UUID(), ageMs: nil, id: second))

    // Its deadline would post a notice, which a test host cannot
    await container.callController.handle(.ringCancelled(id: second))
  }

  @Test("a ring a lock took back from the fetch still hears of its cancel with no notification")
  func cancelledAfterALockInTheFetch() async throws {
    let harness = try ContainerHarness()
    let container = harness.container
    _ = container.singles.value("callKitSystem") {
      CallKitSystem(
        provider: QuietProvider(configuration: CallKitSystem.configuration()),
        controller: QuietCallController())
    }
    let reads = OSAllocatedUnfairLock(initialState: 0)
    _ = container.singles.value("cancelledRingPause") { () -> @Sendable () async -> Void in
      {
        reads.withLock { $0 += 1 }
        try? await Task.sleep(for: .milliseconds(10))
      }
    }
    let ring = "6666666666666666"
    await container.callController.handle(.sessionUsable(true))
    let phase = OSAllocatedUnfairLock(initialState: CallPhase.idle)
    let states = await container.callController.observeState()
    let watch = Task {
      for await state in states { phase.withLock { $0 = state.phase } }
    }
    defer { watch.cancel() }
    #expect(await container.pushRang(uuid: UUID(), ageMs: nil, id: ring))
    await container.callController.handle(.answerTapped)
    #expect(await waitUntil { reads.withLock { $0 } > 2 })

    await container.callController.handle(.sessionUsable(false))
    #expect(await container.callController.state.phase == .pendingUnlock)
    _ = try container.platform.pushStateStore.update { state in
      var next = state
      next.cancelledRings.append(
        RingMark(id: ring, atMs: Int64(Date().timeIntervalSince1970 * 1000)))
      return next
    }

    // Well inside the ring's own deadline, which would post a notice a test host cannot
    #expect(await waitUntil(timeout: .seconds(10)) { phase.withLock { $0 } == .ended })
  }

  @Test("a push during a group call does not ring over it")
  func pushDuringAGroupCall() async throws {
    let container = try ContainerHarness().container
    _ = container.singles.value("groupCallAnswer") {
      GroupCallAnswer(
        ports: GroupCallAnswer.Ports(
          join: { callId, _, _ in
            try? await Task.sleep(for: .seconds(3_600))
            return .started(callId: callId)
          }, isLive: { _ in true }, isLocked: { false }, end: { _, _ in }, hangUp: { _ in },
          leavesTor: { false }, isAppActive: { true },
          showConfirmNeeded: { _ in }, nowMs: { 0 }))
    }
    await container.groupCallAnswer.answered(callId: "call-1", system: nil)

    #expect(await !container.pushRang(uuid: UUID(), ageMs: nil, id: nil))

    #expect(await container.callController.state.phase == .idle)
  }

  /// A process that ended with a group of three in the database, one file for every container here.
  private func anEarlierProcess() async throws {
    let harness = try ContainerHarness()
    try harness.makeDatabase()
    let manager = harness.container.authenticationStateManager
    manager.setSetupCompletedState(true)
    harness.container.keyGate.load(.testKeys())
    try await manager.onLoginSuccess()
    let session = harness.container.session()
    let members = [Self.ourDid, Self.member, "did:peer:2.EzThirdGroupDid"]
    try await session.conversationStore.insertConversation(
      ConversationMapper.toEntity(
        Conversation(
          id: Self.groupId, name: "Family",
          participants: members.map {
            Participant(
              userId: $0, displayName: "P", avatarUrl: nil, role: .member, joinedAt: 0,
              isCurrentUser: $0 == Self.ourDid)
          }, lastMessage: nil, unreadCount: 0, isPinned: false, createdAt: 0, updatedAt: 0,
          type: .group, status: .active, avatarUrl: nil)))
    for member in members {
      _ = try await session.groupMemberStore.insertMember(
        GroupMemberRecord(
          groupId: Self.groupId, groupDid: member, displayName: "P",
          isSelf: member == Self.ourDid, addedAt: 0))
    }
    try await end(harness)
  }

  /// Ends the process of `harness`, whose work would go on and hold the database's one writer.
  private func end(_ harness: ContainerHarness) async throws {
    let manager = harness.container.authenticationStateManager
    #expect(manager.onLocked())
    try #require(await waitUntil { !manager.isAuthenticated })
    try harness.container.session().database.close()
  }

  /// Joins nothing, and records the call each answer was handed over for with its system call.
  private func answerJoins(in container: AppContainer) {
    let joined = joined
    _ = container.singles.value("groupCallAnswer") {
      GroupCallAnswer(
        ports: GroupCallAnswer.Ports(
          join: { callId, _, ring in
            let line = "\(callId) \(ring.system?.uuidString ?? "")"
            joined.withLock { $0.append(line) }
            return .started(callId: callId)
          }, isLive: { _ in true }, isLocked: { false }, end: { _, _ in }, hangUp: { _ in },
          leavesTor: { false }, isAppActive: { true },
          showConfirmNeeded: { _ in }, nowMs: { 0 }))
    }
  }

  /// The Keychain of an unsigned test host refuses every item, and a join mark that cannot be read
  /// holds the session's work, so what waits for that work to end needs preferences it can read.
  private func keepPreferencesInMemory(of container: AppContainer) {
    let keychain = MemoryKeychain()
    _ = container.singles.value("securePreferences") { SecurePreferences(keychain: keychain) }
  }

  /// The app comes to the front and the PIN is entered.
  private func unlock(_ harness: ContainerHarness) async throws {
    try harness.makeDatabase()
    harness.lifecycle.foreground()
    harness.container.keyGate.load(.testKeys())
    try await harness.container.authenticationStateManager.onLoginSuccess()
  }

  /// What the VoIP push does once CallKit shows its call, and CallKit's Answer on
  /// it, before the PIN.
  private func answeredRing(_ uuid: UUID, ringID: String, in container: AppContainer) async throws {
    let controller = container.callController
    #expect(await container.pushRang(uuid: uuid, ageMs: 1_000, id: ringID))
    container.callKitSystem.provider(
      CXProvider(configuration: CallKitSystem.configuration()),
      perform: CXAnswerCallAction(call: uuid))
    for await state in await controller.observeState() where state.phase == .unlocking { break }
  }

  /// Authenticates the socket of dial `index` and delivers the ring, a message of the queue and the
  /// start behind it. Returns the call's id.
  private func deliverRingAndStart(
    on index: Int, ringID: String, in container: AppContainer
  ) async throws -> String {
    let callId = UUID().uuidString.lowercased()
    let socket = try await mediator.authenticate(index)
    mediator.deliver(
      "ring-\(callId)", type: GroupCallRing.type,
      body: GroupCallEndBody(groupId: Self.groupId, callId: callId).encoded(),
      from: Self.member, to: Self.ourDid, on: socket, ringID: ringID)
    mediator.deliver(
      "older-\(callId)", type: "https://didcomm.org/navia/1.0/unknown", body: JSONObject(),
      from: Self.member, to: Self.ourDid, on: socket)
    // The ring is taken before the start is there
    for _ in 0..<500 where await !container.groupRings.taking.contains(callId) {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(await container.groupRings.taking.contains(callId))
    deliverStart(callId, on: socket)
    return callId
  }

  private func deliverStart(_ callId: String, on socket: ScriptedSocket) {
    mediator.deliver(
      "start-\(callId)", type: DIDCommType.gcallStart.rawValue,
      body: GroupCallStartBody(
        groupId: Self.groupId, callId: callId, secret: .random(), video: false
      ).encoded(),
      from: Self.member, to: Self.ourDid, on: socket)
  }
}

/// An account that never says whether this device is its main one, so a pay pass does not end.
private struct SilentPayDevices: PayDevices {
  func isMain() async -> Bool {
    try? await Task.sleep(for: .seconds(3_600))
    return false
  }
  func linked() async -> [String] { [] }
  func send(to deviceId: String, _ items: [SyncItem]) async {}
}

/// What the system was given to show of a ring.
struct Ring: Equatable {
  let name: String?
  let hasVideo: Bool
  let handle: String?
}

/// CallKit's side of the calls the app reports. There is none in a test host, where the real one
/// resets the app's calls and answers no request.
final class QuietProvider: CXProvider {
  let rings = OSAllocatedUnfairLock(initialState: [Ring]())

  override func reportNewIncomingCall(
    with UUID: UUID, update: CXCallUpdate, completion: @escaping @Sendable ((any Error)?) -> Void
  ) {
    let ring = Ring(
      name: update.localizedCallerName, hasVideo: update.hasVideo,
      handle: update.remoteHandle?.value)
    rings.withLock { $0.append(ring) }
    completion(nil)
  }
  override func setDelegate(_ delegate: (any CXProviderDelegate)?, queue: DispatchQueue?) {}
  override func reportCall(with UUID: UUID, updated update: CXCallUpdate) {}
  override func reportCall(with UUID: UUID, endedAt: Date?, reason: CXCallEndedReason) {}
}

/// CallKit's side of the app's requests.
final class QuietCallController: CXCallController {
  override func request(
    _ transaction: CXTransaction, completion: @escaping @Sendable ((any Error)?) -> Void
  ) {
    completion(nil)
  }
}

/// A mediator behind the container's own socket manager: each dial opens a socket the test speaks
/// on, and what it delivers unpacks to the message it was given.
private final class ScriptedMediator: MediatorSocketDialer {
  private struct Dial: MediatorDial {
    let route = MediatorRoute.clearnet
    let mediator: ScriptedMediator

    func open() -> any WebSocketTransport {
      let socket = ScriptedSocket()
      mediator.sockets.withLock { $0.append(socket) }
      return socket
    }
  }

  private static let mediatorDid = "did:peer:2.EzMediatorDid"
  private static let socketDid = "did:peer:2.EzMediatorFacingDid"

  private let navia = FakeSocketNavia(generatedDID: socketDid)
  private let packer = FakeFramePacker()
  private let sockets = OSAllocatedUnfairLock(initialState: [ScriptedSocket]())

  /// The deliveries the app ACKed.
  var acked: [String] {
    packer.plaintexts.filter { $0.optString("type") == MediatorPlaintext.typeAck }
      .compactMap { $0.optJSONObject("body")?.optJSONArray("ids")?.optString(0) }
  }

  /// Puts a socket manager over this mediator in `container`, before anything asked for one.
  @MainActor
  func serve(_ container: AppContainer) {
    packer.answer { _ in .packed(FakeFramePacker.packed) }
    guard
      let endpoint = MediatorEndpoint(
        webSocketURL: "wss://mediator.nyx.test/ws", mediatorDID: Self.mediatorDid)
    else { preconditionFailure("the endpoint does not parse") }
    let monitor = container.webSocketLivenessMonitor
    _ = container.singles.value("webSocketManager") {
      WebSocketManager(
        dialer: self, routeStore: container.mediatorRouteStore, powSolver: FakePowSolver(),
        endpoint: endpoint, packer: packer, navia: navia, readSocketDID: { nil },
        saveSocketDID: { _ in },
        mediatorDidRepository: FakeMediatorDidRepository(did: Self.socketDid),
        inboxJournal: {
          SessionInboxJournal(recorder: { container.session().inboxJournalRecorder })
        },
        ackTracker: AckTracker(), controlCorrelator: container.controlCorrelator,
        lockDeadlineCheck: container.appLockObserver, keyGate: container.keyGate,
        isInForeground: { monitor.isInForeground }, deviceEpoch: FakeDeviceEpoch(),
        supersededState: FakeSuperseded(), buildNumber: 1, closedRefusal: NoClosedRefusal(),
        closedDestination: { _ in })
    }
  }

  func prepare(attempt: Int) async -> (any MediatorDial)? { Dial(mediator: self) }
  func onAuthenticated() {}

  func endSession() {}
  func release() async {}

  /// Takes the AUTH on the socket of dial `index`.
  func authenticate(_ index: Int, session: String = "null") async throws -> ScriptedSocket {
    try #require(await waitUntil { self.sockets.withLock { $0.count > index } }, "no dial")
    let socket = sockets.withLock { $0[index] }
    let auths = {
      self.packer.plaintexts.filter { $0.optString("type") == MediatorPlaintext.typeAuth }
    }
    socket.emit(.opened)
    socket.emit(
      .text(#"{"type":"\#(MediatorDirectFrame.typeHello)","challenge":"yB3_hQ0xk-2pLm9Wq7TzAg"}"#))
    try #require(await waitUntil { auths().count > index }, "no AUTH")
    let frame = #"{"ack":\#(index)}"#
    navia.stubUnpack(
      frame,
      to: message(
        "auth-ack-\(index)", type: MediatorPlaintext.typeAck,
        body: #"{"ids":["\#(auths()[index].optString("id"))"],"session":\#(session)}"#,
        from: Self.mediatorDid,
        to: Self.socketDid))
    socket.emit(.text(frame))
    return socket
  }

  func deliver(
    _ id: String, type: String, body: JSONObject, from: String, to: String,
    on socket: ScriptedSocket, ringID: String? = nil
  ) {
    navia.stubUnpack(
      "jwe-\(id)",
      to: message(id, type: type, body: body.serialized() ?? "", from: from, to: to))
    // A ring id is a frame of the call lane
    let lane = ringID.map { #","lane":"call","age_ms":1000,"ring_id":"\#($0)""# } ?? ""
    socket.emit(.text(#"{"delivery_id":"\#(id)","json":"jwe-\#(id)"\#(lane)}"#))
  }

  private func message(_ id: String, type: String, body: String, from: String, to: String)
    -> UnpackedMessage
  {
    let now = UInt64(Date().timeIntervalSince1970)
    return UnpackedMessage(
      id: id, msgType: type, body: body, from: from, to: [to], createdTime: now,
      expiresTime: now + 86_400)
  }
}

private final class ScriptedSocket: WebSocketTransport {
  let events: AsyncStream<WebSocketEvent>
  private let sink: AsyncStream<WebSocketEvent>.Continuation

  init() { (events, sink) = AsyncStream.makeStream() }

  func emit(_ event: WebSocketEvent) { sink.yield(event) }
  func send(_ text: String) -> Bool { true }
  func close(code: Int, reason: String?) {}
  func cancel() {}
}
