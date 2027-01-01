import Foundation
import GRDB
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxPersistence

/// A join that did not finish: what it erases, what it leaves alone, and what the next process
/// makes of a mark the one before left.
@Suite(.timeLimit(.minutes(1)))
struct JoinStartOverTests {
  private static let nonce = String(repeating: "cd", count: 16)
  private static let root = "did:peer:2.EzRoot1"

  private let db: TestDatabase
  private let transport = FakeDeviceLinkTransport()
  private let wire = ScriptedControlWire()
  private let outbox: SyncOutbox

  init() throws {
    db = try TestDatabase()
    outbox = SyncOutbox(
      store: SyncStore(database: db.database), devices: db.deviceStore,
      conversations: db.conversations, contacts: db.contacts, wire: wire,
      draw: { $0.lowerBound }, clock: ManualClock(wallMillis: 10_000))
  }

  private func rig(
    stage: JoinStage?, setupComplete: Bool = false, restorePending: Bool = false,
    level: PrivacyLevel = .standard, sleeper: any Clock<Duration> = ContinuousClock()
  ) -> JoinRig {
    JoinRig(
      db: db, outbox: outbox, transport: transport, env: LevelEnvironment(chosen: level),
      archive: EmptyLinkArchive(), marker: MemoryJoinMarker(stage), setupComplete: setupComplete,
      restorePending: restorePending, sleeper: sleeper)
  }

  private func refuseQueueing() async throws {
    try await db.database.write { database in
      try database.execute(
        sql: """
          CREATE TRIGGER no_room BEFORE INSERT ON sync_outbox \
          BEGIN SELECT RAISE(ABORT, 'no room'); END
          """)
    }
  }

  @Test("a left that could not be queued is tried again, not taken for sent")
  func unqueuedLeftIsTriedAgain() async throws {
    try await givenPair(main: true)
    try await givenAChat()
    try await refuseQueueing()
    let clock = TestClock()
    let rig = rig(stage: .filed, sleeper: clock)

    #expect(await rig.join.isPending())
    _ = await rig.join.showCode()
    #expect(await waitUntil { clock.deadlines.contains(.at(UnfinishedJoin.retry)) })
    #expect(rig.leaver.notices.isEmpty)
    try await db.database.write { database in try database.execute(sql: "DROP TRIGGER no_room") }

    #expect(
      await waitUntil {
        clock.advance(by: UnfinishedJoin.retry)
        return !rig.leaver.notices.isEmpty
      })
    #expect(wire.sent.contains { $0.envelope.contains("left") })
  }

  @Test("an account delete waits for nothing when its left could not be queued")
  func unqueuedLeftIsNotWaitedFor() async throws {
    try await givenPair(main: true)
    // Something else is owed to the main device, so the queue is not empty
    try await SyncStore(database: db.database).enqueue(
      deviceId: Self.nonce, kind: "read", conversationId: nil, body: "{}", now: 0, replacing: false)
    try await refuseQueueing()
    let clock = TestClock()
    let delete = AccountDeleteSync(
      store: db.deviceStore, directory: db.devices, outbox: outbox, sleeper: clock)
    let done = OSAllocatedUnfairLock(initialState: false)

    let sending = Task {
      await delete.send()
      done.withLock { $0 = true }
    }

    #expect(await waitUntil { done.withLock { $0 } })
    #expect(clock.sleepRequestCount == 0)
    sending.cancel()
  }

  @Test("an account delete that could not be queued is queued again while it waits")
  func unqueuedAccountDeleteIsTriedAgain() async throws {
    try await givenPair(main: false)
    try await refuseQueueing()
    let clock = TestClock()
    let delete = AccountDeleteSync(
      store: db.deviceStore, directory: db.devices, outbox: outbox, sleeper: clock)

    let sending = Task { await delete.send() }
    #expect(await waitUntil { clock.sleepRequestCount > 0 })
    try await db.database.write { database in try database.execute(sql: "DROP TRIGGER no_room") }

    #expect(
      await waitUntil {
        clock.advance(by: .milliseconds(500))
        return wire.sent.contains { $0.envelope.contains("account-delete") }
      })
    sending.cancel()
    await sending.value
  }

  @Test("the answer to the main device's link says that this one gives closings")
  func acceptSaysItGivesClosings() async throws {
    transport.linkBundle = PeerBundle(
      ik: Data(repeating: 1, count: PeerBundle.keyBytes),
      otk: Data(repeating: 2, count: PeerBundle.keyBytes),
      kem: Data(repeating: 3, count: PeerBundle.kemBytes), caps: 1)
    let rig = rig(stage: nil)
    let code = await rig.join.showCode()
    let nonce = try #require(code.flatMap { LinkCodec.parse($0) }?.nonce)

    await rig.join.onLink(
      ourDid: "did:peer:ours", from: "did:peer:main",
      NyxProtocol.LinkBody(nonce: nonce, name: "Phone"))

    let accept = try #require(transport.sentEnvelopes.last)
    #expect(accept.contains("link-accept") && accept.contains(#""closings":true"#))
  }

  private func givenPair(main: Bool) async throws {
    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: Self.nonce, name: "Other", platform: "ios", main: main, linkOurDid: "l-ours",
        linkPeerDid: "l-peer"))
  }

  private func givenAChat() async throws {
    try await db.insert(
      conversationRecord(
        id: "c1",
        participants: [
          participant(Self.root, "Me", isCurrentUser: true),
          participant("did:peer:2.EzAna", "Ana", isCurrentUser: false),
        ]))
  }

  enum WayIn: CaseIterable {
    case login, cancel, newCode
  }

  @Test(
    "a mark left on a main device never erases it",
    arguments: [JoinStage.code, .paired, .filed], WayIn.allCases)
  func mainDeviceIsNeverErased(stage: JoinStage, way: WayIn) async throws {
    try await givenPair(main: false)
    try await givenAChat()
    let rig = rig(stage: stage, setupComplete: true)

    switch way {
    case .login: _ = await rig.join.isPending()
    case .cancel: await rig.join.cancel()
    case .newCode: _ = await rig.join.showCode()
    }

    #expect(await waitUntil { rig.progress.step != .startingOver })
    #expect(rig.leaver.notices.isEmpty)
    #expect(try await db.deviceStore.ownDevice(id: Self.nonce) != nil, "its link stays")
    #expect(try await db.deviceStore.owedUnlinks().isEmpty)
  }

  @Test("a mark that outlasted a complete join erases nothing and keeps the pair")
  func joinedDeviceIsNeverErased() async throws {
    try await givenPair(main: true)
    try await givenAChat()
    try await db.deviceStore.putThisDevice(
      DeviceRecord(
        rootDid: Self.root, deviceDid: "did:mb:me", ik: Data(repeating: 1, count: 32),
        thisDevice: true))
    try await db.deviceStore.putList(
      DeviceListRecord(
        rootDid: Self.root, own: true, version: 2, tag: "t",
        blob: FakeDeviceVerifier.blob(root: Self.root, version: 2, devices: ["did:mb:me"])))
    let rig = rig(stage: .filed, setupComplete: true)

    #expect(!(await rig.join.isPending()))
    _ = await rig.join.showCode()

    #expect(rig.leaver.notices.isEmpty)
    #expect(rig.marker.current == nil)
    #expect(try await db.deviceStore.ownDevice(id: Self.nonce) != nil)
  }

  @Test(
    "a process that ended after the account was filed erases itself and says why",
    arguments: [(false, false), (true, false), (true, true)])
  func diedFiled(setupComplete: Bool, restorePending: Bool) async throws {
    try await givenPair(main: true)
    try await givenAChat()
    let rig = rig(stage: .filed, setupComplete: setupComplete, restorePending: restorePending)
    #expect(rig.progress.step == .startingOver)

    #expect(await rig.join.isPending())
    #expect(await rig.join.showCode() == nil)

    #expect(await waitUntil { rig.leaver.notices == [.linkUnfinished] })
    #expect(wire.sent.contains { $0.envelope.contains("left") }, "the main device is told")
    #expect(await waitUntil { rig.progress.step == .idle })
  }

  @Test(
    "after a join that started over, the unlink of the next one is not swallowed",
    arguments: [JoinStage?.none, .filed])
  func unlinkAfterAStartOver(next: JoinStage?) async throws {
    try await givenPair(main: true)
    try await givenAChat()
    let rig = rig(stage: .filed)
    #expect(await rig.join.showCode() == nil)
    #expect(await waitUntil { rig.progress.step == .idle })
    // The second join, complete or still being filed
    if let next { try rig.marker.mark(next) }

    let swallowed = try await rig.join.resetBeforeDone()

    #expect(swallowed == (next != nil))
    if swallowed {
      #expect(await waitUntil { rig.leaver.notices == [.linkUnfinished, .linkUnfinished] })
    }
  }

  @Test("an unlink while an undo finds the join complete after all still leaves the account")
  func unlinkDuringASettlingUndo() async throws {
    try await givenPair(main: true)
    try await givenAChat()
    try await db.deviceStore.putThisDevice(
      DeviceRecord(
        rootDid: Self.root, deviceDid: "did:mb:me", ik: Data(repeating: 1, count: 32),
        thisDevice: true))
    try await db.deviceStore.putList(
      DeviceListRecord(
        rootDid: Self.root, own: true, version: 2, tag: "t",
        blob: FakeDeviceVerifier.blob(root: Self.root, version: 2, devices: ["did:mb:me"])))
    let rig = rig(stage: .filed, setupComplete: true)

    _ = await rig.join.showCode()
    // As `LinkSyncItems` does with it
    if try await !rig.join.resetBeforeDone() { await rig.leaver.leave(notice: nil) }

    #expect(await waitUntil { rig.leaver.notices == [nil] })
  }

  @Test("a graph built while the mark could not be read does not hold a join for good")
  func unreadMarkThatWasNotThere() async throws {
    let rig = rig(stage: nil)
    rig.progress.set(.startingOver)

    await rig.join.settleUnread()

    #expect(rig.progress.step == .done)
  }

  @Test("a second join that has to start over in the same process does too")
  func startsOverTwice() async throws {
    try await givenPair(main: true)
    try await givenAChat()
    let rig = rig(stage: .filed)
    #expect(await rig.join.showCode() == nil)
    #expect(await waitUntil { rig.progress.step == .idle })

    try rig.marker.mark(.filed)
    #expect(await rig.join.showCode() == nil)

    #expect(await waitUntil { rig.leaver.notices == [.linkUnfinished, .linkUnfinished] })
    #expect(await waitUntil { rig.progress.step == .idle })
  }

  @Test("a process that ended with a pair and nothing filed starts over from a new code")
  func diedPaired() async throws {
    try await givenPair(main: true)
    transport.sendResult = .unconfirmed
    let rig = rig(stage: .paired)

    #expect(await rig.join.isPending())
    _ = await rig.join.showCode()

    #expect(rig.leaver.notices.isEmpty, "the PIN is kept")
    #expect(rig.marker.current == .code)
    #expect(try await db.deviceStore.ownDevice(id: Self.nonce) == nil)
    #expect(try await db.deviceStore.owedUnlinks().map(\.id) == [Self.nonce], "owed a left")
  }

  @Test(
    "an unlink before the join is done starts it over, and after it is a real one",
    arguments: [(JoinStage?.none, false), (.paired, false), (.filed, true)])
  func unlinkBeforeDone(stage: JoinStage?, erases: Bool) async throws {
    try await givenPair(main: true)
    try await givenAChat()
    let rig = rig(stage: stage)

    #expect(try await rig.join.resetBeforeDone() == (stage != nil))

    if erases {
      #expect(await waitUntil { rig.leaver.notices == [.linkUnfinished] })
    } else {
      #expect(rig.leaver.notices.isEmpty)
    }
    #expect(wire.sent.isEmpty, "the main device ended the link itself")
  }

  @Test("a mark that cannot be read leaves the join pending and erases nothing")
  func unreadableMark() async throws {
    try await givenPair(main: true)
    let rig = rig(stage: .filed)
    rig.marker.failsToRead(true)

    #expect(await rig.join.isPending())
    await rig.join.cancel()
    #expect(await rig.join.showCode() == nil)

    #expect(rig.leaver.notices.isEmpty)
    #expect(try await db.deviceStore.ownDevice(id: Self.nonce) != nil)
  }
}

struct LevelEnvironment: LinkEnvironment {
  let chosen: PrivacyLevel
  func level() async -> PrivacyLevel { chosen }
  func subscribed() async -> Bool { true }
  func deviceName() -> String { "Tablet" }
  func platform() -> String { "ios" }
}
