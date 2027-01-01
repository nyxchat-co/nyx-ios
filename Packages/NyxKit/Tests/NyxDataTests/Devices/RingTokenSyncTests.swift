import Foundation
@preconcurrency import Navia
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData

/// The ring tokens the main device gives its linked devices, so that they can call a contact's
/// devices without a root key.
@Suite(.timeLimit(.minutes(1)))
struct RingTokenSyncTests {
  private let storage: TestDatabase
  private let wire = ScriptedControlWire()
  private let outbox: SyncOutbox

  init() async throws {
    storage = try TestDatabase()
    outbox = SyncOutbox(
      store: SyncStore(database: storage.database), devices: storage.deviceStore,
      conversations: storage.conversations, contacts: ContactStore(database: storage.database),
      wire: wire, draw: { $0.lowerBound }, clock: ManualClock(wallMillis: 1_000))
    try await storage.insert(
      conversationRecord(
        id: "chat",
        participants: [
          participant("did:peer:2.EzOurs", "", isCurrentUser: true),
          participant("did:peer:2.EzPeer", "Ana", isCurrentUser: false),
        ]))
    try await storage.listDevices("did:peer:2.EzPeer", ["did:peer:2.EzPeerPhone"])
    try await storage.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "tablet", name: "Tablet", platform: "ios", main: false, linkOurDid: "o",
        linkPeerDid: "p"))
  }

  private let derivations = OSAllocatedUnfairLock(initialState: 0)

  private func sync(
    main: Bool = true, derive: Bool = true, level: String? = nil,
    failing: (callee: String, error: DidCommError)? = nil, mailboxes: Set<String> = []
  ) -> RingTokenSync {
    let derivations = derivations
    return RingTokenSync(
      store: storage.deviceStore, directory: storage.devices,
      roots: OwnRoots(conversations: storage.conversations, groupMembers: storage.groupMembers),
      outbox: outbox, level: { level }, isMailbox: { mailboxes.contains($0) },
      derive: { _, callee in
        derivations.withLock { $0 += 1 }
        if let failing, failing.callee == callee { throw failing.error }
        return derive ? Data(repeating: UInt8(callee.utf8.count), count: 32) : nil
      })
  }

  /// What waits for the device `id`, as `kind` or, for a ring token, the callee it rings.
  private func queued(_ id: String = "tablet") async throws -> [String] {
    try await SyncStore(database: storage.database).pending(deviceId: id).map { row in
      try JSONObject(parsing: row.body).optNonEmptyString("callee") ?? row.kind
    }
  }

  /// The main device with a name chosen, a settings revision held and `told` as the level told.
  private func givenSettings(named: Bool = true, told: PrivacyLevel? = .tor) async throws {
    let store = SyncStore(database: storage.database)
    try await store.putRev("settings", 7)
    let account = AccountStore(database: storage.database)
    try await account.setDisplayName("Ana")
    if named { try await account.setNameRev(4) }
    if let told {
      try await storage.deviceStore.noteSentLevel(
        try #require(PrivacyLevel.allCases.firstIndex(of: told)))
    }
  }

  private var sentText: String { wire.sent.map(\.envelope).joined() }

  @Test("a linked device is given a token for each DID of each contact, once")
  func givesOnce() async throws {
    await sync().give()
    await sync().give()

    #expect(sentText.contains("did:peer:2.EzPeer\""))
    #expect(sentText.contains("did:peer:2.EzPeerPhone"))
    #expect(sentText.components(separatedBy: "\"callee\"").count - 1 == 2)
  }

  @Test("a chat on a mailbox gives its tokens to a device only once its pair is a mailbox too")
  func mailboxChatStaysWithMailboxDevices() async throws {
    await sync(mailboxes: ["did:peer:2.EzOurs"]).give()
    #expect(try await queued().isEmpty)
    #expect(wire.sent.isEmpty)
    #expect(derivations.withLock { $0 } == 0)

    // Nothing was noted as given: the pair that is a mailbox now is given all of them
    await sync(mailboxes: ["did:peer:2.EzOurs", "o"]).give()
    #expect(sentText.contains("did:peer:2.EzPeerPhone"))
  }

  @Test("a contact that has just become active is queued for the linked devices, not sent")
  func newContactWaitsForAFrame() async throws {
    await sync().contactActive(conversationId: "chat")

    #expect(wire.sent.isEmpty)
    #expect(try await SyncStore(database: storage.database).pending(deviceId: "tablet").count == 2)

    await outbox.flush()
    #expect(sentText.contains("did:peer:2.EzPeerPhone"))
  }

  @Test("a token is derived once for a DID, and never again after every device has it")
  func derivesOnlyWhatIsOwed() async throws {
    await sync().give()
    let first = derivations.withLock { $0 }
    await sync().give()

    #expect(first == 2)
    #expect(derivations.withLock { $0 } == first)
  }

  @Test("a token that cannot be derived is not given and is tried again later")
  func closedNaviaGivesNothing() async throws {
    await sync(derive: false).give()
    #expect(wire.sent.isEmpty)

    await sync().give()
    #expect(sentText.contains("did:peer:2.EzPeerPhone"))
  }

  @Test("a linked device gives no ring tokens")
  func linkedDeviceGivesNothing() async throws {
    try await storage.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "main", name: "Phone", platform: "android", main: true, linkOurDid: "o2",
        linkPeerDid: "p2"))

    await sync().give()

    #expect(wire.sent.isEmpty)
  }

  @Test("a ring token given to a linked device is kept for its callee")
  func linkedDeviceKeepsTheToken() async throws {
    let gifts = DeviceGifts(store: storage.deviceStore, takeTokens: { _ in })
    let item = RingItems.item(
      RingGift(callee: "did:peer:2.EzPeerPhone", token: Data(repeating: 9, count: 32)))
    guard case .linking(_, let body) = item else { return }

    try await gifts.ring(body)

    #expect(
      try await storage.deviceStore.ringToken(callee: "did:peer:2.EzPeerPhone")
        == Data(repeating: 9, count: 32))
  }

  @Test("a ring token that cannot be kept fails, so the frame that brought it is not acknowledged")
  func ringTokenThatCannotBeKept() async throws {
    let gifts = DeviceGifts(store: storage.deviceStore, takeTokens: { _ in })
    let item = RingItems.item(
      RingGift(callee: "did:peer:2.EzPeerPhone", token: Data(repeating: 9, count: 32)))
    guard case .linking(_, let body) = item else { return }
    try storage.database.close()

    await #expect(throws: NyxDatabaseError.closed) { try await gifts.ring(body) }
  }

  @Test(
    "a linked device heard to keep ring tokens is queued all of them once more, behind the name and level"
  )
  func givesAgain() async throws {
    await sync().give()
    let sent = wire.sent.count
    try await givenSettings()

    await sync(level: "medium").giveAgain(deviceId: "tablet")

    #expect(
      try await queued() == ["settings", "did:peer:2.EzPeer", "did:peer:2.EzPeerPhone"])
    #expect(wire.sent.count == sent)

    await outbox.flush()
    await sync(level: "medium").giveAgain(deviceId: "tablet")
    #expect(try await queued().isEmpty)
  }

  @Test(
    "the settings go again only as they were told: the name with the time it was chosen, the level while it is no guess and in force",
    arguments: [
      (true, PrivacyLevel.tor, "medium", "Ana", "medium"),
      (false, PrivacyLevel.tor, "medium", nil, "medium"),
      (true, nil, "medium", "Ana", nil),
      (true, PrivacyLevel.maximum, "standard", "Ana", nil),
      (true, PrivacyLevel.maximum, nil, "Ana", nil),
      (false, PrivacyLevel.standard, nil, nil, nil),
    ] as [(Bool, PrivacyLevel?, String?, String?, String?)])
  func settingsAgain(
    named: Bool, told: PrivacyLevel?, inForce: String?, name: String?, level: String?
  ) async throws {
    try await givenSettings(named: named, told: told)

    await sync(level: inForce).giveAgain(deviceId: "tablet")

    let rows = try await SyncStore(database: storage.database).pending(deviceId: "tablet")
    let items = try rows.compactMap { SyncItem.decode(try JSONObject(parsing: $0.body)) }
    let settings = items.compactMap { item -> SyncSettingsState? in
      guard case .settings(let state) = item else { return nil }
      return state
    }
    // With neither name nor level it still goes, for what it says of the main device
    #expect(
      settings == [
        SyncSettingsState(
          rev: 7, name: name, level: level, nameRev: name == nil ? nil : 4, holdsUnmoved: true)
      ])
    #expect(try await storage.deviceStore.gaveRingsAgain(deviceId: "tablet"))
  }

  @Test("with nothing ever told the item goes under 0, naming neither name nor level")
  func neverTold() async throws {
    await sync(level: "medium").giveAgain(deviceId: "tablet")

    let rows = try await SyncStore(database: storage.database).pending(deviceId: "tablet")
    let first = try #require(rows.first)
    #expect(
      SyncItem.decode(try JSONObject(parsing: first.body))
        == .settings(SyncSettingsState(rev: 0, name: nil, level: nil, holdsUnmoved: true)))
  }

  @Test(
    "it is not noted as done while a token could not be stored, and is for one the keys never make",
    arguments: [
      (DidCommError.DatabaseError(message: ""), false),
      (DidCommError.ValidationError(message: ""), true),
    ])
  func notedOnlyWhenStored(error: DidCommError, isDone: Bool) async throws {
    await sync(failing: ("did:peer:2.EzPeer", error)).giveAgain(deviceId: "tablet")

    #expect(try await queued() == ["settings", "did:peer:2.EzPeerPhone"])
    #expect(try await storage.deviceStore.gaveRingsAgain(deviceId: "tablet") == isDone)
  }

  @Test("it is not noted as done while Navia is closed, and is done the next time")
  func notNotedWhileClosed() async throws {
    await sync(derive: false).giveAgain(deviceId: "tablet")
    #expect(try await !storage.deviceStore.gaveRingsAgain(deviceId: "tablet"))

    await sync().giveAgain(deviceId: "tablet")

    #expect(
      try await queued() == ["settings", "did:peer:2.EzPeer", "did:peer:2.EzPeerPhone"])
    #expect(try await storage.deviceStore.gaveRingsAgain(deviceId: "tablet"))
  }

  @Test("a move of ours gives the tokens of the new pair, to a device that was given them again")
  func moveForgetsWhatWasGiven() async throws {
    try await storage.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "old", name: "Old", platform: "ios", main: false, linkOurDid: "o3",
        linkPeerDid: "p3"))
    await sync().giveAgain(deviceId: "tablet")
    await sync().give()
    await outbox.flush()

    await sync().forgetGiven(movedRoot: "did:peer:2.EzOurs")
    await sync().give(flush: false)

    #expect(try await queued() == ["did:peer:2.EzPeer", "did:peer:2.EzPeerPhone"])
    #expect(try await queued("old").isEmpty)
  }

  @Test("the note goes with the device it is of")
  func noteGoesWithTheDevice() async throws {
    let devices = storage.deviceStore
    try await devices.noteRingsAgain(deviceId: "tablet")
    try await devices.noteRingsAgain(deviceId: "other")

    try await devices.deleteOwnDevice(id: "tablet")
    #expect(try await devices.devicesGivenRingsAgain() == ["other"])

    try await devices.deleteAllOwnDevices()
    #expect(try await devices.devicesGivenRingsAgain().isEmpty)
  }
}
