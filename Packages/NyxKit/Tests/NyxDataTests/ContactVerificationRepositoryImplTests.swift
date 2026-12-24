import Foundation
import GRDB
import NyxDomain
import NyxFixtures
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxPersistence

/// Contact verification end to end over two real databases, one per phone, with the real
/// fingerprints and the real wire shapes (`known`, `shown`, the `contact-confirm` proof): nyx-android's
/// `ContactVerificationFlowTest`. What an in-person scan verifies on both sides, what a link or an
/// image does not, and the later scan of "My QR" that verifies a chat that already exists without a
/// prompt on either side.
@Suite(.timeLimit(.minutes(1)))
struct ContactVerificationRepositoryImplTests {
  private static let nonce = "9f86d081884c7d659a2feaa0c55ad015"
  private static let now: Int64 = 1_800_000_000_000

  // The pairwise DIDs of the chat the two phones already have
  private static let aInChat = "did:peer:2.Ez6LSaliceInChat"
  private static let bInChat = "did:peer:2.Ez6LSbobInChat"

  // The fresh DID the scanner minted for a scan of the inviter's code
  private static let bScanDid = "did:peer:2.Ez6LSbobFreshScan"
  private static let aInviteDid = "did:peer:2.Ez6LSaliceInviteCode"

  /// One phone: its database, its repository and the fakes the repository advertises through.
  private final class Phone: Sendable {
    let db: TestDatabase
    let advertiser = FakeMediatorAdvertising()
    let navia = RecordingDidKeyRemover()
    let folding = RecordingChatFolding()
    let shownCodes = OSAllocatedUnfairLock(initialState: [ShownCode]())
    /// The merges kept on an accept, as (our DID, the peer's DID, the old chat), and whether one is waiting.
    let parked = OSAllocatedUnfairLock(initialState: [[String]]())
    /// The DIDs of contacts this phone has not heard from since it was restored.
    let silent = OSAllocatedUnfairLock(initialState: Set<String>())
    let acceptWaits = OSAllocatedUnfairLock(initialState: true)
    let repository: ContactVerificationRepositoryImpl

    /// The codes this phone shows and never exported.
    var shown: [ShownCode] {
      get { shownCodes.withLock { $0 } }
      set { shownCodes.withLock { $0 = newValue } }
    }

    /// The chats folded so far, as (folded, kept).
    var folded: [[String]] { folding.calls }

    /// With `messages` the chats are folded and brought back by the real message repository.
    init(_ messages: MessageHarness? = nil) throws {
      db = try messages?.db ?? TestDatabase()
      repository = ContactVerificationRepositoryImpl(
        conversationStore: db.conversations, contactStore: db.contacts,
        outboxStore: MessageControlOutboxStore(database: db.database),
        transaction: GRDBTransactionRunner(database: db.database), advertiser: advertiser,
        navia: navia, folding: messages?.repository ?? folding,
        shownCodes: { [shownCodes] in shownCodes.withLock { $0 } },
        parkMerge: { [parked, acceptWaits] ours, peer, old, mends in
          guard acceptWaits.withLock({ $0 }) else { return false }
          parked.withLock { $0.append([ours, peer, old] + (mends ? ["mends"] : [])) }
          return true
        },
        sessionCount: { [silent] _, peer in silent.withLock { $0.contains(peer) } ? 0 : 1 },
        mended: { _, _, _ in },
        clock: ManualClock(wallMillis: ContactVerificationRepositoryImplTests.now),
        log: NyxLog(.contacts))
    }

    func put(
      _ id: String, ours: String, peer: String, _ status: ConversationStatus,
      intake: String? = nil, nonce: String? = nil, pair: [UInt8]? = nil, age: Int64 = 1_000,
      hidden: Bool = false, blocked: Bool = false
    ) async throws {
      var record = conversationRecord(
        id: id, status: status, name: "n",
        participants: [
          participant(ours, "Me", isCurrentUser: true),
          participant(peer, "Contact", isCurrentUser: false),
        ], timestamp: ContactVerificationRepositoryImplTests.now - age)
      record.scanIntake = intake
      record.scanNonce = nonce
      record.pairSecret = pair.map(Base64Url.encode)
      record.isHidden = hidden
      record.blocked = blocked
      try await db.insert(record)
    }

    func row(_ id: String) async throws -> ConversationRecord? {
      try await db.conversations.getConversationById(id)
    }

    func verifiedVia(_ id: String) async throws -> String? { try await row(id)?.verifiedVia }

    var outbox: [MessageControlOutboxRecord] {
      get async throws { try await MessageControlOutboxStore(database: db.database).getAll() }
    }
  }

  private func mergeBody(of row: MessageControlOutboxRecord) throws -> ContactMergeBody {
    let payload = try #require(row.payload)
    let json = try JSONObject(parsing: payload)
    return try #require(ContactMergeBody.decode(.object(json)))
  }

  private func proofOf(_ row: MessageControlOutboxRecord) throws -> [UInt8] {
    let payload = try #require(row.payload)
    return Array(try #require(Base64Url.decode(payload, length: ContactFingerprint.proofBytes)))
  }

  // MARK: First contact

  @Test("an in-person QR scan verifies both sides and clears what the scanner kept")
  func inPersonScan() async throws {
    let scanner = try Phone()
    let inviter = try Phone()
    try await scanner.put("scan", ours: Self.bScanDid, peer: Self.aInviteDid, .pending)
    try await inviter.put("invite", ours: Self.aInviteDid, peer: Self.bScanDid, .pending)
    #expect(
      try await scanner.repository.recordScan(
        conversationId: "scan", intake: .camera, nonce: Self.nonce))
    let shown = InviteVerificationBody.parseShown(
      .object(try JSONObject(parsing: #"{"shown":true}"#)))

    #expect(try await inviter.repository.activateShownInvite(conversationId: "invite"))
    #expect(
      try await scanner.repository.activateScan(conversationId: "scan", shown: shown, pair: nil))

    #expect(try await inviter.verifiedVia("invite") == "INVITE")
    #expect(try await scanner.verifiedVia("scan") == "INVITE")
    let row = try #require(try await scanner.row("scan"))
    #expect(row.status == "ACTIVE")
    #expect(row.scanNonce == nil && row.scanIntake == nil)
    #expect(scanner.advertiser.advertisedLater == [Self.bScanDid])
    #expect(inviter.advertiser.advertisedLater == [Self.aInviteDid])
  }

  @Test(
    "a link never verifies the scanner, a camera scan needs the shown claim, and a scan never recorded does not verify"
  )
  func onlyAShownCameraScanVerifies() async throws {
    let cases: [(ScanIntake?, Bool, String)] = [
      (.link, true, "link"), (.camera, false, "camera, not shown"),
      (nil, true, "never recorded"),
    ]
    for (intake, shown, name) in cases {
      let scanner = try Phone()
      try await scanner.put("scan", ours: Self.bScanDid, peer: Self.aInviteDid, .pending)
      if let intake {
        _ = try await scanner.repository.recordScan(
          conversationId: "scan", intake: intake, nonce: Self.nonce)
      }

      #expect(
        try await scanner.repository.activateScan(conversationId: "scan", shown: shown, pair: nil),
        "\(name)")

      #expect(try await scanner.row("scan")?.status == "ACTIVE", "\(name)")
      #expect(try await scanner.verifiedVia("scan") == nil, "\(name)")
    }
  }

  @Test("a redelivered accept activates nothing a second time and changes nothing")
  func redeliveredAccept() async throws {
    let scanner = try Phone()
    try await scanner.put("scan", ours: Self.bScanDid, peer: Self.aInviteDid, .pending)
    _ = try await scanner.repository.recordScan(
      conversationId: "scan", intake: .camera, nonce: Self.nonce)
    #expect(
      try await scanner.repository.activateScan(conversationId: "scan", shown: true, pair: nil))
    let first = try await scanner.row("scan")

    #expect(
      try await !scanner.repository.activateScan(conversationId: "scan", shown: true, pair: nil))

    #expect(try await scanner.row("scan") == first)
  }

  @Test("every intake keeps its nonce, and only a pending row takes a scan")
  func recordsEveryNonce() async throws {
    let scanner = try Phone()
    try await scanner.put("scan", ours: Self.bScanDid, peer: Self.aInviteDid, .pending)
    try await scanner.put("active", ours: Self.bInChat, peer: Self.aInChat, .active)

    _ = try await scanner.repository.recordScan(
      conversationId: "scan", intake: .link, nonce: Self.nonce)
    #expect(try await scanner.row("scan")?.scanIntake == "LINK")
    #expect(try await scanner.row("scan")?.scanNonce == Self.nonce)
    _ = try await scanner.repository.recordScan(conversationId: "scan", intake: .camera, nonce: " ")
    #expect(try await scanner.row("scan")?.scanNonce == nil)
    #expect(
      try await !scanner.repository.recordScan(
        conversationId: "active", intake: .camera, nonce: Self.nonce))
  }

  // MARK: Recognition, in-person proof and merge

  private static let pair = [UInt8](0..<32)
  private static let codeDid = "did:peer:2.Ez6LSaliceCode"
  private static let newAlice = "did:peer:2.Ez6LSaliceNewChat"
  private static let newBob = "did:peer:2.Ez6LSbobNewChat"

  /// Both phones hold the chat, with the pair secret the accept gave them.
  private func chatOnBothPhones(
    alice: Phone? = nil, bob: Phone? = nil, pair: [UInt8]? = Self.pair
  ) async throws -> (alice: Phone, bob: Phone) {
    let alice = try alice ?? Phone()
    let bob = try bob ?? Phone()
    try await alice.put("chat", ours: Self.aInChat, peer: Self.bInChat, .active, pair: pair)
    try await bob.put("chat", ours: Self.bInChat, peer: Self.aInChat, .active, pair: pair)
    return (alice, bob)
  }

  @Test("an accept's pair secret is kept on the row, and none is kept when it carried none")
  func activationKeepsThePair() async throws {
    for pair in [Self.pair, nil] {
      let scanner = try Phone()
      try await scanner.put("scan", ours: Self.bScanDid, peer: Self.aInviteDid, .pending)

      #expect(
        try await scanner.repository.activateScan(conversationId: "scan", shown: false, pair: pair))

      #expect(try await scanner.row("scan")?.pairSecret == pair.map(Base64Url.encode))
    }
  }

  @Test(
    "the owner tags its kept chats, most recent first, and never a hidden, blocked, pending or pair-less one"
  )
  func tagsOnlyKeptChats() async throws {
    let alice = try Phone()
    try await alice.put("old", ours: "did:a1", peer: "did:b1", .active, pair: Self.pair, age: 3_000)
    try await alice.put(
      "new", ours: "did:a2", peer: "did:b2", .active, pair: [UInt8](10..<42), age: 1_000)
    try await alice.put("none", ours: "did:a3", peer: "did:b3", .active, pair: nil)
    try await alice.put("wait", ours: "did:a4", peer: "did:b4", .pending, pair: Self.pair)
    try await alice.put(
      "hid", ours: "did:a5", peer: "did:b5", .active, pair: Self.pair, hidden: true)
    try await alice.put(
      "blk", ours: "did:a6", peer: "did:b6", .active, pair: Self.pair, blocked: true)

    let tags = try await alice.repository.knownTags(codeDid: Self.codeDid, nonce: Self.nonce)

    let kept = [[UInt8](10..<42), Self.pair]
    let working = kept.map {
      ContactFingerprint.knownTag(pair: $0, codeDid: Self.codeDid, nonce: Self.nonce)
    }
    let mendable = kept.map {
      ContactFingerprint.mendTag(pair: $0, codeDid: Self.codeDid, nonce: Self.nonce)
    }
    #expect(tags == working + mendable)
    #expect(
      try await alice.repository.mendTags(codeDid: Self.codeDid, nonce: Self.nonce) == mendable)
  }

  @Test("the scanner finds the chat the owner's set names, and no other chat, code or nonce")
  func recognisesTheContact() async throws {
    let (alice, bob) = try await chatOnBothPhones()
    let real = try await alice.repository.knownTags(codeDid: Self.codeDid, nonce: Self.nonce)
    let set = try #require(KnownTags(bytes: KnownTags.build(real)))

    let found = try await bob.repository.recognise(
      known: set, codeDid: Self.codeDid, nonce: Self.nonce)
    #expect(found == KnownChat(conversationId: "chat", contactName: "Contact"))

    #expect(
      try await bob.repository.recognise(
        known: set, codeDid: Self.codeDid, nonce: "another")
        == nil)
    #expect(
      try await bob.repository.recognise(
        known: set, codeDid: "did:other", nonce: Self.nonce)
        == nil)
    let stranger = try Phone()
    try await stranger.put("chat", ours: "did:x", peer: "did:y", .active, pair: [UInt8](100..<132))
    #expect(
      try await stranger.repository.recognise(
        known: set, codeDid: Self.codeDid, nonce: Self.nonce) == nil)
  }

  @Test("a hidden chat is never recognised")
  func hiddenChatsAreNotRecognised() async throws {
    let (alice, bob) = try await chatOnBothPhones()
    let real = try await alice.repository.knownTags(codeDid: Self.codeDid, nonce: Self.nonce)
    let set = try #require(KnownTags(bytes: KnownTags.build(real)))
    try await bob.db.database.write {
      try $0.execute(sql: "UPDATE conversations SET is_hidden = 1 WHERE id = 'chat'")
    }

    #expect(
      try await bob.repository.recognise(
        known: set, codeDid: Self.codeDid, nonce: Self.nonce) == nil)
  }

  @Test(
    "'verified in person' marks the chat, queues one proof the code's owner accepts, and repeats queue no second"
  )
  func verifiedInPerson() async throws {
    let (alice, bob) = try await chatOnBothPhones()

    #expect(
      try await bob.repository.confirmInPerson(
        conversationId: "chat", codeDid: Self.codeDid, nonce: Self.nonce))
    #expect(
      try await bob.repository.confirmInPerson(
        conversationId: "chat", codeDid: Self.codeDid, nonce: Self.nonce))

    #expect(try await bob.verifiedVia("chat") == "SCAN")
    let rows = try await bob.outbox
    #expect(rows.count == 1)
    let row = try #require(rows.first)
    #expect(row.kind == ControlOutboxKind.confirm.rawValue && row.recipientDid == Self.aInChat)
    let proof = try proofOf(row)

    alice.shown = [ShownCode(nonce: Self.nonce, did: Self.codeDid)]
    #expect(
      try await alice.repository.applyContactConfirm(
        conversationId: "chat", peerDid: Self.bInChat, ourDid: Self.aInChat, proof: proof))
    #expect(try await alice.verifiedVia("chat") == "SCAN")
  }

  @Test(
    "a confirm for a code that is not shown any more, or was made for another chat, verifies nothing"
  )
  func confirmNeedsALiveCode() async throws {
    let (alice, bob) = try await chatOnBothPhones()
    _ = try await bob.repository.confirmInPerson(
      conversationId: "chat", codeDid: Self.codeDid, nonce: Self.nonce)
    let queued = try await bob.outbox
    let proof = try proofOf(try #require(queued.first))

    alice.shown = []
    #expect(
      try await !alice.repository.applyContactConfirm(
        conversationId: "chat", peerDid: Self.bInChat, ourDid: Self.aInChat, proof: proof))

    alice.shown = [ShownCode(nonce: Self.nonce, did: Self.codeDid)]
    #expect(
      try await !alice.repository.applyContactConfirm(
        conversationId: "chat", peerDid: "did:peer:2.Ez6LSsomeoneElse", ourDid: Self.aInChat,
        proof: proof))
    #expect(try await alice.verifiedVia("chat") == nil)
  }

  @Test("only an active direct chat can be confirmed in person")
  func confirmNeedsAnActiveChat() async throws {
    let bob = try Phone()
    try await bob.put("wait", ours: Self.bInChat, peer: Self.aInChat, .pending, pair: Self.pair)

    #expect(
      try await !bob.repository.confirmInPerson(
        conversationId: "wait", codeDid: Self.codeDid, nonce: Self.nonce))
    #expect(try await bob.outbox.isEmpty)
  }

  /// The new chat of a second pairing, on both phones, beside the old one.
  private func twoChatsOnBothPhones() async throws -> (alice: Phone, bob: Phone) {
    let (alice, bob) = try await chatOnBothPhones()
    try await alice.put(
      "new", ours: Self.newAlice, peer: Self.newBob, .active, pair: [UInt8](50..<82))
    try await bob.put(
      "new", ours: Self.newBob, peer: Self.newAlice, .active, pair: [UInt8](50..<82))
    return (alice, bob)
  }

  @Test(
    "a merge queues its frame in the old chat before the new chat is folded, and the peer folds on the proof"
  )
  func mergeFoldsBothSides() async throws {
    let (alice, bob) = try await twoChatsOnBothPhones()

    #expect(try await bob.repository.mergeChats(keeping: "chat", folding: "new"))

    #expect(bob.folded == [["new", "chat"]])
    let queued = try await bob.outbox
    let row = try #require(queued.first)
    #expect(row.kind == ControlOutboxKind.merge.rawValue && row.conversationId == "chat")
    #expect(row.recipientDid == Self.aInChat)
    let merge = try mergeBody(of: row)
    #expect(merge.didNewSelf == Self.newBob && merge.didNewPeer == Self.newAlice)

    #expect(
      try await alice.repository.applyContactMerge(
        conversationId: "chat", peerDid: Self.bInChat, ourDid: Self.aInChat, merge: merge))
    #expect(alice.folded == [["new", "chat"]])
  }

  @Test(
    "a merge that comes before the new chat is active is kept for its accept, and folded once it is"
  )
  func mergeWaitsForTheAccept() async throws {
    let (alice, bob) = try await twoChatsOnBothPhones()
    try await alice.db.database.write {
      try $0.execute(sql: "UPDATE conversations SET status = 'PENDING' WHERE id = 'new'")
    }
    _ = try await bob.repository.mergeChats(keeping: "chat", folding: "new")
    let merge = try mergeBody(of: try #require(try await bob.outbox.first))

    #expect(
      try await alice.repository.applyContactMerge(
        conversationId: "chat", peerDid: Self.bInChat, ourDid: Self.aInChat, merge: merge))
    #expect(alice.folded.isEmpty)
    #expect(alice.parked.withLock { $0 } == [[Self.newAlice, Self.newBob, "chat"]])

    try await alice.db.database.write {
      try $0.execute(sql: "UPDATE conversations SET status = 'ACTIVE' WHERE id = 'new'")
    }
    #expect(
      try await alice.repository.foldInto(folding: "new", keeping: "chat", mends: false) == "chat")
    #expect(alice.folded == [["new", "chat"]])

    alice.acceptWaits.withLock { $0 = false }
    try await alice.db.database.write {
      try $0.execute(sql: "UPDATE conversations SET status = 'PENDING' WHERE id = 'new'")
    }
    #expect(
      try await !alice.repository.applyContactMerge(
        conversationId: "chat", peerDid: Self.bInChat, ourDid: Self.aInChat, merge: merge))
  }

  @Test(
    "nothing is folded into or out of a blocked or hidden chat, and a merge never recognises a blocked one"
  )
  func mergeSkipsBlockedAndHiddenChats() async throws {
    for column in ["blocked", "is_hidden"] {
      let (alice, bob) = try await twoChatsOnBothPhones()
      _ = try await bob.repository.mergeChats(keeping: "chat", folding: "new")
      let merge = try mergeBody(of: try #require(try await bob.outbox.first))
      for phone in [alice, bob] {
        try await phone.db.database.write {
          try $0.execute(sql: "UPDATE conversations SET \(column) = 1 WHERE id = 'chat'")
        }
      }
      let (fresh, _) = try await twoChatsOnBothPhones()
      try await fresh.db.database.write {
        try $0.execute(sql: "UPDATE conversations SET \(column) = 1 WHERE id = 'chat'")
      }

      #expect(
        try await !alice.repository.applyContactMerge(
          conversationId: "chat", peerDid: Self.bInChat, ourDid: Self.aInChat, merge: merge),
        "\(column)")
      #expect(try await !fresh.repository.mergeChats(keeping: "chat", folding: "new"), "\(column)")
      #expect(
        try await fresh.repository.foldInto(folding: "new", keeping: "chat", mends: false) == nil)
      #expect(alice.folded.isEmpty && alice.parked.withLock { $0.isEmpty })
    }

    let (alice, bob) = try await chatOnBothPhones()
    let real = try await alice.repository.knownTags(codeDid: Self.codeDid, nonce: Self.nonce)
    let set = try #require(KnownTags(bytes: KnownTags.build(real)))
    try await bob.db.database.write {
      try $0.execute(sql: "UPDATE conversations SET blocked = 1 WHERE id = 'chat'")
    }
    #expect(
      try await bob.repository.recognise(known: set, codeDid: Self.codeDid, nonce: Self.nonce)
        != nil)
    try await bob.put("new", ours: Self.newBob, peer: Self.newAlice, .active)
    #expect(
      try await bob.repository.foldIntoKnown(
        conversationId: "new", known: set, codeDid: Self.codeDid, nonce: Self.nonce) == nil)
  }

  @Test("two chats folded into the same old chat owe two merge frames")
  func secondMergeKeepsTheFirst() async throws {
    let (_, bob) = try await twoChatsOnBothPhones()
    try await bob.put("third", ours: "did:b3", peer: "did:a3", .active, pair: [UInt8](60..<92))

    #expect(try await bob.repository.mergeChats(keeping: "chat", folding: "new"))
    #expect(try await bob.repository.mergeChats(keeping: "chat", folding: "third"))

    let rows = try await bob.outbox.filter { $0.kind == ControlOutboxKind.merge.rawValue }
    #expect(rows.count == 2)
    #expect(Set(rows.map(\.targetWireId)) == ["new", "third"])
  }

  @Test(
    "a merge with a wrong proof, for a chat with other DIDs or with no pair secret folds nothing")
  func mergeIsChecked() async throws {
    let (alice, bob) = try await twoChatsOnBothPhones()
    alice.acceptWaits.withLock { $0 = false }
    _ = try await bob.repository.mergeChats(keeping: "chat", folding: "new")
    let queued = try await bob.outbox
    let merge = try mergeBody(of: try #require(queued.first))

    var forged = merge
    forged.proof[0] ^= 1
    var elsewhere = merge
    elsewhere.didNewPeer = "did:peer:2.Ez6LSnobody"
    elsewhere.proof = ContactFingerprint.mergeProof(
      pair: Self.pair, didNewSelf: elsewhere.didNewSelf, didNewPeer: elsewhere.didNewPeer)
    for bad in [forged, elsewhere] {
      #expect(
        try await !alice.repository.applyContactMerge(
          conversationId: "chat", peerDid: Self.bInChat, ourDid: Self.aInChat, merge: bad))
    }

    let (bareAlice, _) = try await chatOnBothPhones(pair: nil)
    bareAlice.acceptWaits.withLock { $0 = false }
    #expect(
      try await !bareAlice.repository.applyContactMerge(
        conversationId: "chat", peerDid: Self.bInChat, ourDid: Self.aInChat, merge: merge))
    #expect(alice.folded.isEmpty && bareAlice.folded.isEmpty)
  }

  @Test("the chat that stays needs a pair secret, and both chats must be active and direct")
  func mergeNeedsAPairAndActiveChats() async throws {
    let (_, noPair) = try await twoChatsOnBothPhones()
    try await noPair.db.database.write {
      try $0.execute(sql: "UPDATE conversations SET pair_secret = NULL WHERE id = 'chat'")
    }
    #expect(try await !noPair.repository.mergeChats(keeping: "chat", folding: "new"))

    let (_, pending) = try await twoChatsOnBothPhones()
    try await pending.db.database.write {
      try $0.execute(sql: "UPDATE conversations SET status = 'PENDING' WHERE id = 'new'")
    }
    #expect(try await !pending.repository.mergeChats(keeping: "chat", folding: "new"))
    #expect(try await pending.outbox.isEmpty && pending.folded.isEmpty && noPair.folded.isEmpty)
  }

  // MARK: A chat a restore left dead

  private func known(_ tags: [UInt8]...) throws -> KnownTags {
    try #require(KnownTags(bytes: KnownTags.build(tags)))
  }

  @Test(
    "a chat that is silent on either end is brought back, and the new one stays alone when the owner's app cannot"
  )
  func bringsBackASilentChat() async throws {
    let works = ContactFingerprint.knownTag(
      pair: Self.pair, codeDid: Self.codeDid, nonce: Self.nonce)
    let mends = ContactFingerprint.mendTag(
      pair: Self.pair, codeDid: Self.codeDid, nonce: Self.nonce)
    let foreign = ContactFingerprint.mendTag(
      pair: [UInt8](100..<132), codeDid: Self.codeDid, nonce: Self.nonce)
    let cases: [(silent: Bool, tags: KnownTags, calls: [[String]])] = [
      (false, try known(works, mends), [["new", "chat"]]),
      (false, try known(mends), [["new", "chat", "brought back", "contact restored"]]),
      (true, try known(works, mends), [["new", "chat", "brought back"]]),
      (true, try known(works), []),
      (false, try known(foreign), []),
    ]
    for (index, item) in cases.enumerated() {
      let (_, bob) = try await twoChatsOnBothPhones()
      if item.silent { bob.silent.withLock { $0 = [Self.aInChat] } }

      let kept = try await bob.repository.foldIntoKnown(
        conversationId: "new", known: item.tags, codeDid: Self.codeDid, nonce: Self.nonce)

      #expect(kept == (item.calls.isEmpty ? nil : "chat"), "case \(index)")
      #expect(bob.folded == item.calls, "case \(index)")
      #expect(
        try await
          (bob.repository.recognise(
            known: item.tags, codeDid: Self.codeDid, nonce: Self.nonce) != nil) == (index == 0),
        "case \(index)")
    }
  }

  @Test(
    "a merge that comes in the new chat brings back the chat whose proof it carries, now or once the new one is active"
  )
  func mergeInTheNewChatBringsBack() async throws {
    let merge = ContactMergeBody(
      didNewSelf: Self.newBob, didNewPeer: Self.newAlice,
      proof: ContactFingerprint.mergeProof(
        pair: Self.pair, didNewSelf: Self.newBob, didNewPeer: Self.newAlice))
    var forged = merge
    forged.proof[0] ^= 1
    let (alice, _) = try await twoChatsOnBothPhones()
    func apply(_ merge: ContactMergeBody) async throws -> Bool {
      try await alice.repository.applyContactMerge(
        conversationId: "new", peerDid: Self.newBob, ourDid: Self.newAlice, merge: merge)
    }

    #expect(try await !apply(forged))
    try await alice.db.execute("UPDATE conversations SET status = 'PENDING' WHERE id = 'new'")
    #expect(try await apply(merge))
    #expect(alice.folded.isEmpty)
    #expect(alice.parked.withLock { $0 } == [[Self.newAlice, Self.newBob, "chat", "mends"]])

    try await alice.db.execute("UPDATE conversations SET status = 'ACTIVE' WHERE id = 'new'")
    #expect(
      try await alice.repository.foldInto(folding: "new", keeping: "chat", mends: true) == "chat")
    #expect(try await apply(merge))
    let broughtBack = ["new", "chat", "brought back", "contact restored"]
    #expect(alice.folded == [broughtBack, broughtBack])

    for column in ["blocked", "is_hidden"] {
      try await alice.db.execute(
        "UPDATE conversations SET blocked = 0, is_hidden = 0 WHERE id = 'chat'")
      try await alice.db.execute("UPDATE conversations SET \(column) = 1 WHERE id = 'chat'")
      #expect(try await !apply(merge), "\(column)")
    }
  }

  /// Alice restored from an archive older than a move, so her chat names a DID of Bob's that is
  /// gone. The steps of the invite that look for a chat of the same person run on both phones, over
  /// the real message repository.
  @Test(
    "a new invite brings a dead chat back in its place, whoever shows the code and however it travels",
    arguments: [true, false], [true, false])
  func newInviteBringsTheChatBack(restoredShows: Bool, wordCode: Bool) async throws {
    for bothMoved in [true, false] {
      let alice = try Phone(MessageHarness())
      let bob = try Phone(MessageHarness())
      let bobMoved = "did:peer:2.Ez6LSbobMoved"
      let aliceNow = bothMoved ? "did:peer:2.Ez6LSaliceMoved" : Self.aInChat
      try await alice.put(
        "chat", ours: Self.aInChat, peer: Self.bInChat, .active, pair: Self.pair)
      try await bob.put("chat", ours: bobMoved, peer: aliceNow, .active, pair: Self.pair)
      alice.silent.withLock { $0 = [Self.bInChat] }
      for (phone, sender, contact) in [
        (alice, Self.bInChat, Self.bInChat), (bob, aliceNow, aliceNow),
      ] {
        try await phone.db.store(message("m", in: "chat", from: sender, status: .delivered))
        try await phone.db.contacts.insertContact(
          ContactRecord(id: "chat", displayName: "Contact", did: contact))
      }
      let (owner, scanner) = restoredShows ? (alice, bob) : (bob, alice)
      let scanDid = Self.newBob

      let shown = try await owner.repository.knownTags(codeDid: Self.codeDid, nonce: Self.nonce)
      if !wordCode {
        let set = try #require(KnownTags(bytes: KnownTags.build(shown)))
        #expect(
          try await scanner.repository.recognise(
            known: set, codeDid: Self.codeDid, nonce: Self.nonce) == nil)
      }
      try await owner.put(
        "new", ours: Self.codeDid, peer: scanDid, .active, pair: [UInt8](50..<82))
      try await scanner.put(
        "new", ours: scanDid, peer: Self.codeDid, .active, pair: [UInt8](50..<82))
      let named =
        wordCode
        ? shown : try await owner.repository.mendTags(codeDid: Self.codeDid, nonce: Self.nonce)
      let kept = try await scanner.repository.foldIntoKnown(
        conversationId: "new", known: try #require(KnownTags(bytes: KnownTags.build(named))),
        codeDid: Self.codeDid, nonce: Self.nonce)
      #expect(kept == "chat")
      let merge = try #require(try await scanner.outbox.first { $0.kind == "MERGE" })
      #expect(merge.recipientDid == Self.codeDid)
      #expect(
        try await owner.repository.applyContactMerge(
          conversationId: "new", peerDid: scanDid, ourDid: Self.codeDid,
          merge: try mergeBody(of: merge)))

      for (phone, ours, peer) in [
        (owner, Self.codeDid, scanDid), (scanner, scanDid, Self.codeDid),
      ] {
        let chats = try await phone.db.conversations.getActiveDirectConversations()
        #expect(chats.map(\.id) == ["chat"])
        let chat = try #require(chats.first)
        let sides = ConversationMapper.toDomainModel(chat).participants
        #expect(sides.first(where: \.isCurrentUser)?.userId == ours)
        #expect(sides.first { !$0.isCurrentUser }?.userId == peer)
        #expect(chat.pairSecret == Base64Url.encode([UInt8](50..<82)))
        #expect(try await phone.db.messages.getMessageById("m")?.senderId == peer)
        #expect(try await phone.db.contacts.getContactById("chat")?.did == peer)
        let lines = try await phone.db.database.read { db in
          try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM messages WHERE type = 'SYSTEM'")
        }
        #expect(lines == (phone === bob ? 1 : 0), "only Bob is told that the contact restored")
      }
    }
  }

  // MARK: Digits and the link

  private func fixtureCase() throws -> JSONObject {
    try #require(try ControlFramesFixture.entries("fingerprints").first)
  }

  @Test(
    "the Advanced digits are the fixture digits on both sides, twelve groups of five, not verified yet"
  )
  func digitsOnBothSides() async throws {
    let entry = try fixtureCase()
    let a = entry.optString("did_a")
    let b = entry.optString("did_b")
    let phoneA = try Phone()
    let phoneB = try Phone()
    try await phoneA.put("chat", ours: a, peer: b, .active)
    try await phoneB.put("chat", ours: b, peer: a, .active)

    let onA = try #require(try await phoneA.repository.securityOf(conversationId: "chat"))
    let onB = try #require(try await phoneB.repository.securityOf(conversationId: "chat"))

    #expect(onA.digits == entry.optString("digits"))
    #expect(onB.digits == entry.optString("digits"))
    #expect(onA.digitGroups.count == 12)
    #expect(onA.digitGroups.joined() == onA.digits)
    #expect(!onA.verified)
  }

  @Test(
    "the link of one side is a match on the other, own on the same side, and none for strangers")
  func linkResolution() async throws {
    let entry = try fixtureCase()
    let a = entry.optString("did_a")
    let b = entry.optString("did_b")
    let phoneA = try Phone()
    let phoneB = try Phone()
    try await phoneA.put("chat", ours: a, peer: b, .active)
    try await phoneB.put("chat", ours: b, peer: a, .active)
    let security = try #require(try await phoneA.repository.securityOf(conversationId: "chat"))
    let linkOfA = try #require(VerifyLinkCodec.decode(security.link))

    #expect(
      try await phoneB.repository.resolveLink(linkOfA)
        == .match(conversationId: "chat", contactName: "Contact"))
    #expect(try await phoneA.repository.resolveLink(linkOfA) == .own)
    let stranger = try #require(
      VerifyLinkCodec.decode(
        VerifyLinkCodec.encode(mine: "did:peer:2.Ez6LSx", theirs: "did:peer:2.Ez6LSy")))
    #expect(try await phoneB.repository.resolveLink(stranger) == .none)
  }

  @Test("a chat verified by the link keeps that method and time, and a later mark changes neither")
  func firstMarkStays() async throws {
    let phone = try Phone()
    try await phone.put("chat", ours: Self.bInChat, peer: Self.aInChat, .active)

    #expect(try await phone.repository.markVerified(conversationId: "chat", via: .link))
    #expect(try await !phone.repository.markVerified(conversationId: "chat", via: .digits))

    #expect(try await phone.verifiedVia("chat") == "LINK")
    #expect(try await phone.row("chat")?.verifiedAt == Self.now)
    #expect(try await phone.repository.securityOf(conversationId: "chat")?.verified == true)
  }

  @Test(
    "a clear drops the method and time of any verification once, and a later mark works",
    arguments: ["INVITE", "SCAN", "LINK", "DIGITS"])
  func clearVerification(via: String) async throws {
    let phone = try Phone()
    try await phone.put("chat", ours: Self.bInChat, peer: Self.aInChat, .active)
    let verified = try #require(VerifiedVia(rawValue: via))
    #expect(try await phone.repository.markVerified(conversationId: "chat", via: verified))

    #expect(try await phone.repository.clearVerification(conversationId: "chat"))
    #expect(try await phone.verifiedVia("chat") == nil)
    #expect(try await phone.row("chat")?.verifiedAt == nil)
    #expect(try await phone.repository.securityOf(conversationId: "chat")?.verified == false)
    #expect(try await !phone.repository.clearVerification(conversationId: "chat"))
    #expect(try await phone.repository.markVerified(conversationId: "chat", via: .digits))
  }

  @Test("only an active direct chat can be marked verified or read")
  func onlyActiveDirect() async throws {
    let phone = try Phone()
    try await phone.put("pending", ours: Self.aInChat, peer: Self.bInChat, .pending)

    for id in ["pending", "missing"] {
      #expect(try await !phone.repository.markVerified(conversationId: id, via: .digits), "\(id)")
      #expect(try await phone.repository.securityOf(conversationId: id) == nil, "\(id)")
    }
  }
}

/// A `DidKeyRemoving` that records the DIDs it was asked to let go of.
final class RecordingChatFolding: ChatFolding {
  private let recorded = OSAllocatedUnfairLock(initialState: [[String]]())

  var calls: [[String]] { recorded.withLock { $0 } }

  func foldDirectConversation(_ conversationId: String, into keptId: String) async throws -> Bool {
    recorded.withLock { $0.append([conversationId, keptId]) }
    return true
  }

  func mendDirectConversation(
    _ conversationId: String, into keptId: String, contactRestored: Bool,
    alongside: @escaping @Sendable () async throws -> Void
  ) async throws -> Bool {
    try await alongside()
    recorded.withLock {
      $0.append(
        [conversationId, keptId, "brought back"] + (contactRestored ? ["contact restored"] : []))
    }
    return true
  }
}

final class RecordingDidKeyRemover: DidKeyRemoving {
  private let dids = OSAllocatedUnfairLock(initialState: [String]())

  var removed: [String] { dids.withLock { $0 } }

  func removeDidKeysIfOpen(_ did: String) async throws {
    dids.withLock { $0.append(did) }
  }
}
