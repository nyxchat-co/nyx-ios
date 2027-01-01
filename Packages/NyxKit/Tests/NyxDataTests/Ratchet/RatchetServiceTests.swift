import Foundation
import NyxDomain
import NyxFoundation
import NyxLogicTestSupport
import NyxNavia
import NyxNetwork
import NyxProtocol
import Testing
import os

@testable import NyxData
@testable import NyxPersistence

/// `RatchetService` over the real vodozemac engine and a SQLCipher database per device
/// (navia's `docs/protocol.md`): the session in both roles, the receive step
/// inside the journal's transaction, the decrypt-failure classification, and the `init` rules.
@Suite(.timeLimit(.minutes(2)))
struct RatchetServiceTests {
  static let now: Int64 = 1_800_000_000_000

  let clock = ManualClock(wallMillis: now)

  private func peers() throws -> (alice: RatchetPeer, bob: RatchetPeer) {
    (
      try RatchetPeer(did: "did:peer:2.EzAlice", clock: clock, seed: 1),
      try RatchetPeer(did: "did:peer:2.EzBob", clock: clock, seed: 2)
    )
  }

  /// Alice scans Bob's bundle: her session is outbound, her first frame the pre-key message.
  private func started() async throws -> (alice: RatchetPeer, bob: RatchetPeer) {
    let (alice, bob) = try peers()
    let bundle = try await bob.service.mintBundle(ourDid: bob.did)
    #expect(
      try await alice.service.startOutbound(ourDid: alice.did, peerDid: bob.did, bundle: bundle))
    return (alice, bob)
  }

  // MARK: - Session setup

  @Test("the scanner's session is outbound: its first frame builds the inviter's session")
  func inviterRoleSetup() async throws {
    let (alice, bob) = try await started()
    #expect(try await bob.service.hasSession(ourDid: bob.did, peerDid: alice.did) == false)

    let first = try await alice.seal("m-1", to: bob)
    let outcome = try await bob.receive(first, from: alice)

    // The inviter opens the pre-key message, files the inner message under its own id and has a
    // session now; it pinned the sender's identity key
    #expect(outcome.row?.messageId == "m-1")
    #expect(outcome.row?.payload == "doc:m-1")
    #expect(try await bob.service.hasSession(ourDid: bob.did, peerDid: alice.did))
    let pinned = try await bob.storage.ratchet.getPeer(ourDid: bob.did, peerDid: alice.did)
    #expect(pinned?.peerIk?.count == 32)

    // And it answers on that session: a normal message the scanner opens
    let reply = try await bob.seal("m-2", to: alice)
    #expect(try await alice.receive(reply, from: bob).row?.messageId == "m-2")
  }

  @Test("a bundle changed on the way opens no session, and the key it names is not burned")
  func tamperedBundlesOpenNothing() async throws {
    let bob = try RatchetPeer(did: "did:peer:2.EzBob", clock: clock, seed: 2)
    let carol = try RatchetPeer(did: "did:peer:2.EzCarol", clock: clock, seed: 3)
    let bundle = try await bob.service.mintBundle(ourDid: bob.did)
    let other = try await carol.service.mintBundle(ourDid: carol.did)
    let forged: [(String, PeerBundle)] = [
      // Both capability bytes are in the key derivation, so a byte changed on the path derives
      // other keys on the two sides
      (
        "caps changed",
        PeerBundle(ik: bundle.ik, otk: bundle.otk, kem: bundle.kem, caps: bundle.caps ^ 1)
      ),
      (
        "another party's kem",
        PeerBundle(ik: bundle.ik, otk: bundle.otk, kem: other.kem, caps: bundle.caps)
      ),
    ]

    for (index, (name, bundle)) in forged.enumerated() {
      let mallory = try RatchetPeer(did: "did:peer:2.EzMallory\(index)", clock: clock, seed: 10)
      _ = try await mallory.service.startOutbound(
        ourDid: mallory.did, peerDid: bob.did, bundle: bundle)
      let frame = try await mallory.seal("forged-\(index)", to: bob)

      let outcome = try await bob.receive(frame, from: mallory)

      #expect(outcome.row == nil, "\(name)")
      #expect(try await !bob.service.hasSession(ourDid: bob.did, peerDid: mallory.did), "\(name)")
    }

    // The honest scanner still opens the same bundle: the failed attempts left its key in place
    let alice = try RatchetPeer(did: "did:peer:2.EzAlice", clock: clock, seed: 1)
    _ = try await alice.service.startOutbound(ourDid: alice.did, peerDid: bob.did, bundle: bundle)
    let first = try await alice.seal("m-1", to: bob)
    #expect(try await bob.receive(first, from: alice).row?.messageId == "m-1")
  }

  @Test("an init makes the acceptor's session outbound, with a hello owed to the sender")
  func acceptorRoleSetup() async throws {
    let (alice, bob) = try peers()
    bob.directory.know(bob.did, alice.did)
    let envelope = try #require(
      try await alice.service.buildInit(ourDid: alice.did, peerDid: bob.did, reason: .new))
    let body = try #require(try JSONObject(parsing: envelope).optJSONObject("body"))

    let outcome = try await bob.service.acceptInit(
      ourDid: bob.did, peerDid: alice.did, createdTimeSeconds: Self.now / 1_000, body: body)

    #expect(outcome == .accepted)
    #expect(try await bob.service.hasSession(ourDid: bob.did, peerDid: alice.did))
    // The hello is owed from the moment the session exists, and is not a resend
    let owed = try #require(try await bob.service.owedOf(ourDid: bob.did, peerDid: alice.did))
    #expect(owed.hello)
    #expect(!owed.resend)

    // Her side has no session yet: Bob's first frame, the hello, is what gives her one
    let hello = try await bob.service.encrypt(
      ourDid: bob.did, peerDid: alice.did,
      plaintext: RatchetWire.innerBytes(
        id: "hello-1", type: RatchetWire.typeHello, body: "{}", createdTime: Self.now))
    #expect(try await alice.receive(hello, from: bob).row?.messageId == "hello-1")
    #expect(try await alice.service.hasSession(ourDid: alice.did, peerDid: bob.did))

    try await bob.service.helloDone(ourDid: bob.did, peerDid: alice.did)
    #expect(try await bob.service.owedOf(ourDid: bob.did, peerDid: alice.did) == nil)
  }

  @Test("the side that asked for the session owes the resend when its answer arrives")
  func askerOwesResend() async throws {
    let (alice, bob) = try peers()
    bob.directory.know(bob.did, alice.did)
    let envelope = try #require(
      try await alice.service.buildInit(ourDid: alice.did, peerDid: bob.did, reason: .failed))
    let body = try #require(try JSONObject(parsing: envelope).optJSONObject("body"))
    _ = try await bob.service.acceptInit(
      ourDid: bob.did, peerDid: alice.did, createdTimeSeconds: Self.now / 1_000, body: body)

    // A failed init says the sender lost messages: the acceptor owes the resend as well
    let owed = try #require(try await bob.service.owedOf(ourDid: bob.did, peerDid: alice.did))
    #expect(owed.hello && owed.resend)

    // The asker owes its own resend once the first frame of the new session arrives
    let first = try await bob.seal("m-1", to: alice)
    _ = try await alice.receive(first, from: bob)
    let askerOwes = try await alice.service.owedOf(ourDid: alice.did, peerDid: bob.did)
    #expect(askerOwes?.resend == true)
  }

  @Test("starting a session from the bundle in use again keeps the first one")
  func sameBundleTwice() async throws {
    let (alice, bob) = try peers()
    let bundle = try await bob.service.mintBundle(ourDid: bob.did)

    #expect(
      try await alice.service.startOutbound(ourDid: alice.did, peerDid: bob.did, bundle: bundle))
    #expect(
      try await !alice.service.startOutbound(ourDid: alice.did, peerDid: bob.did, bundle: bundle))
    #expect(try await alice.storage.ratchet.sessionCount(ourDid: alice.did, peerDid: bob.did) == 1)
  }

  @Test("a session made is nudged to the readers of sessionReady")
  func sessionReadyNudge() async throws {
    let (alice, bob) = try peers()
    let bundle = try await bob.service.mintBundle(ourDid: bob.did)
    var ready = alice.service.sessionReady.makeAsyncIterator()

    _ = try await alice.service.startOutbound(ourDid: alice.did, peerDid: bob.did, bundle: bundle)

    let next = await ready.next()
    #expect(next == SessionReady(ourDid: alice.did, peerDid: bob.did))
  }

  // MARK: - Receiving

  @Test("frames that arrive out of order all open")
  func outOfOrder() async throws {
    let (alice, bob) = try await started()
    let one = try await alice.seal("m-1", to: bob)
    let two = try await alice.seal("m-2", to: bob)
    let three = try await alice.seal("m-3", to: bob)

    // The pre-key message first (it builds the session), then the rest backwards
    #expect(try await bob.receive(one, from: alice).row?.messageId == "m-1")
    #expect(try await bob.receive(three, from: alice).row?.messageId == "m-3")
    #expect(try await bob.receive(two, from: alice).row?.messageId == "m-2")
    #expect(try await bob.pendingIds().sorted() == ["m-1", "m-2", "m-3"])
  }

  @Test("a frame already in the journal is never decrypted again")
  func replayInsideTheJournal() async throws {
    let (alice, bob) = try await started()
    let ct = try await alice.seal("m-1", to: bob)
    let first = try await bob.receive(ct, from: alice)

    // The same frame again: the engine would say Duplicate, the journal answers before it
    let again = try await bob.receive(ct, from: alice)

    #expect(first.row?.messageId == "m-1")
    #expect(again.dropReason == nil)
    #expect(again.row?.messageId == "m-1")
    #expect(again.row?.payload == "doc:m-1")
    #expect(try await bob.pendingIds() == ["m-1"])
  }

  @Test("a kill between the decrypt and DONE leaves the plaintext in the journal")
  func killBetweenDecryptAndDone() async throws {
    let (alice, bob) = try await started()
    let ct = try await alice.seal("m-1", to: bob)
    _ = try await bob.receive(ct, from: alice)

    // The process dies before the handlers ran: nothing settled the row
    let revived = try bob.restarted()

    #expect(try await revived.pendingIds() == ["m-1"])
    let pending = try await revived.journal.pending()
    #expect(pending.first?.payload == "doc:m-1")
    // The mediator redelivers the frame: it is the same row, and opens no second time
    let again = try await revived.receive(ct, from: alice)
    #expect(again.row?.messageId == "m-1")
    #expect(again.row?.state == .pending)
    #expect(try await revived.service.hasSession(ourDid: bob.did, peerDid: alice.did))
  }

  @Test("a frame whose journal row is gone is a duplicate: its key is spent")
  func duplicateOfAPrunedRow() async throws {
    let (alice, bob) = try await started()
    let ct = try await alice.seal("m-1", to: bob)
    let first = try await bob.receive(ct, from: alice)
    let digest = try #require(first.row?.frameDigest)
    _ = try await bob.journal.markDone(digest)
    _ = try await bob.journal.pruneSettled(before: Self.now + 1)

    let outcome = try await bob.receive(ct, from: alice, digest: "another-digest")

    #expect(outcome.dropReason == .duplicate)
  }

  @Test("a frame no session opens asks the peer for a reset")
  func undecryptableAsksForAReset() async throws {
    let (alice, bob) = try await started()
    bob.directory.know(bob.did, alice.did)
    let first = try await alice.seal("m-1", to: bob)
    _ = try await bob.receive(first, from: alice)
    let second = try await alice.seal("m-2", to: bob)
    // Bob loses his sessions with Alice, as a restore does
    try await bob.service.forgetPeer(ourDid: bob.did, peerDid: alice.did)

    let outcome = try await bob.receive(second, from: alice)

    // A pair this device has no record of at all is a restore, not a failure
    #expect(outcome.dropReason == .resetRequested)
    let asks = bob.initSender.all
    #expect(asks.map(\.peerDid) == [alice.did])
    #expect(asks.first?.reason == .restored)
  }

  @Test("a frame that predates our newest session is dropped as stale, with no reset")
  func staleFrame() async throws {
    let (alice, bob) = try await started()
    bob.directory.know(bob.did, alice.did)
    let first = try await alice.seal("m-1", to: bob)
    _ = try await bob.receive(first, from: alice)
    let reply = try await bob.seal("r-1", to: alice)
    _ = try await alice.receive(reply, from: bob)
    // A normal message of the old session, still on its way
    let old = try await alice.seal("m-2", to: bob)
    // Bob starts over with a fresh bundle of Alice's: his newest session is younger than the frame
    clock.advance(by: .seconds(60))
    try await bob.service.forgetPeer(ourDid: bob.did, peerDid: alice.did)
    let fresh = try await alice.service.mintBundle(ourDid: alice.did)
    _ = try await bob.service.startOutbound(ourDid: bob.did, peerDid: alice.did, bundle: fresh)

    let outcome = try await bob.receive(old, from: alice, createdTimeSeconds: Self.now / 1_000)

    #expect(outcome.dropReason == .stale)
    #expect(bob.initSender.all.isEmpty)
  }

  @Test("a failed decrypt from a DID that is no peer asks for nothing")
  func unknownSenderAsksForNothing() async throws {
    let (alice, bob) = try await started()
    let ct = try await alice.seal("m-1", to: bob)
    // Alice's session was never made on Bob's side, and Bob does not know her
    let outcome = try await bob.receive(Data(ct.dropLast(3)), from: alice)

    #expect(outcome.dropReason != nil)
    #expect(bob.initSender.all.isEmpty)
  }

  @Test("a pre-key message under another identity key than the pinned one is refused")
  func mismatchedIdentityKey() async throws {
    let (alice, bob) = try peers()
    let bobBundle = try await bob.service.mintBundle(ourDid: bob.did)
    let aliceBundle = try await alice.service.mintBundle(ourDid: alice.did)
    // Bob pinned Alice's identity key when he scanned her bundle
    _ = try await bob.service.startOutbound(
      ourDid: bob.did, peerDid: alice.did, bundle: aliceBundle)
    // Mallory has the keys of her own, and starts a session to Bob's bundle claiming to be Alice
    let mallory = try RatchetPeer(did: "did:peer:2.EzMallory", clock: clock, seed: 9)
    _ = try await mallory.service.startOutbound(
      ourDid: mallory.did, peerDid: bob.did, bundle: bobBundle)
    let forged = try await mallory.seal("m-1", to: bob)

    let outcome = try await bob.receive(forged, from: alice)

    #expect(outcome.dropReason == .mismatchedIdentityKey)
    #expect(try await bob.pendingIds().isEmpty)
  }

  @Test("garbage is dropped as malformed and changes nothing")
  func malformed() async throws {
    let (alice, bob) = try await started()
    bob.directory.know(bob.did, alice.did)

    let outcome = try await bob.receive(Data([1, 2, 3]), from: alice)

    #expect(outcome.dropReason != nil)
    #expect(try await bob.pendingIds().isEmpty)
  }

  // MARK: - Init

  @Test("an init is limited to one per ten minutes, except one after a restore")
  func initRateLimit() async throws {
    let (alice, bob) = try peers()

    let first = try await alice.service.buildInit(
      ourDid: alice.did, peerDid: bob.did, reason: .failed)
    let second = try await alice.service.buildInit(
      ourDid: alice.did, peerDid: bob.did, reason: .failed)
    let restored = try await alice.service.buildInit(
      ourDid: alice.did, peerDid: bob.did, reason: .restored, haveUntil: 5)

    #expect(first != nil)
    #expect(second == nil)
    let text = try #require(restored)
    let body = try #require(try JSONObject(parsing: text).optJSONObject("body"))
    #expect(body.optString("reason") == "restored")
    #expect(body.optLong("have_until") == 5)

    clock.advance(by: .seconds(601))
    #expect(
      try await alice.service.buildInit(ourDid: alice.did, peerDid: bob.did, reason: .new) != nil)
  }

  @Test("an init whose bundle is not whole or is refused by the engine starts no session")
  func initWithABadBundle() async throws {
    let (alice, bob) = try peers()
    let envelope = try #require(
      try await alice.service.buildInit(ourDid: alice.did, peerDid: bob.did, reason: .new))
    let good = try #require(try JSONObject(parsing: envelope).optJSONObject("body"))
    bob.directory.know(bob.did, alice.did)
    var noKem = good
    _ = noKem.remove("kem")
    var textCaps = good
    textCaps.put("caps", "0")
    var zeroKeys = good
    zeroKeys.put("ik", Base64Url.encode(Data(count: 32)))
    zeroKeys.put("otk", Base64Url.encode(Data(count: 32)))

    for body in [noKem, textCaps, zeroKeys] {
      let outcome = try await bob.service.acceptInit(
        ourDid: bob.did, peerDid: alice.did, createdTimeSeconds: Self.now / 1_000, body: body)

      #expect(outcome == .refusedMalformed)
      #expect(try await bob.storage.ratchet.sessionCount(ourDid: bob.did, peerDid: alice.did) == 0)
    }
  }

  @Test("an init from a DID that is no peer is refused, one that is stale is too")
  func initRefusals() async throws {
    let (alice, bob) = try peers()
    let envelope = try #require(
      try await alice.service.buildInit(ourDid: alice.did, peerDid: bob.did, reason: .new))
    let body = try #require(try JSONObject(parsing: envelope).optJSONObject("body"))

    let stranger = try await bob.service.acceptInit(
      ourDid: bob.did, peerDid: alice.did, createdTimeSeconds: Self.now / 1_000, body: body)
    bob.directory.know(bob.did, alice.did)
    let old = try await bob.service.acceptInit(
      ourDid: bob.did, peerDid: alice.did, createdTimeSeconds: Self.now / 1_000 - 31 * 86_400,
      body: body)
    let malformed = try await bob.service.acceptInit(
      ourDid: bob.did, peerDid: alice.did, createdTimeSeconds: Self.now / 1_000, body: JSONObject())

    #expect(stranger == .refusedUnknownPeer)
    #expect(old == .refusedStale)
    #expect(malformed == .refusedMalformed)
    #expect(try await bob.service.hasSession(ourDid: bob.did, peerDid: alice.did) == false)
  }

  @Test("an init older than the last one taken from the same peer is refused")
  func initOrder() async throws {
    let (alice, bob) = try peers()
    bob.directory.know(bob.did, alice.did)
    let envelope = try #require(
      try await alice.service.buildInit(ourDid: alice.did, peerDid: bob.did, reason: .new))
    let body = try #require(try JSONObject(parsing: envelope).optJSONObject("body"))
    let at = Self.now / 1_000

    let first = try await bob.service.acceptInit(
      ourDid: bob.did, peerDid: alice.did, createdTimeSeconds: at, body: body)
    let replay = try await bob.service.acceptInit(
      ourDid: bob.did, peerDid: alice.did, createdTimeSeconds: at, body: body)

    #expect(first == .accepted)
    #expect(replay == .refusedStale)
  }

  @Test("an init is taken from a peer once per ten minutes whatever its reason, and again after")
  func initTakenOncePerInterval() async throws {
    let (alice, bob) = try peers()
    bob.directory.know(bob.did, alice.did)
    let envelope = try #require(
      try await alice.service.buildInit(ourDid: alice.did, peerDid: bob.did, reason: .new))
    let body = try #require(try JSONObject(parsing: envelope).optJSONObject("body"))
    let at = Self.now / 1_000

    let first = try await bob.service.acceptInit(
      ourDid: bob.did, peerDid: alice.did, createdTimeSeconds: at + 1, body: body)
    let second = try await bob.service.acceptInit(
      ourDid: bob.did, peerDid: alice.did, createdTimeSeconds: at + 2, body: body)
    clock.advance(by: .seconds(601))
    let third = try await bob.service.acceptInit(
      ourDid: bob.did, peerDid: alice.did, createdTimeSeconds: at + 3, body: body)

    #expect(first == .accepted)
    #expect(second == .refusedRateLimited)
    #expect(third == .accepted)
  }

  @Test("an init from a group DID no roster lists yet is held until the roster names the sender")
  func heldInit() async throws {
    let (alice, bob) = try peers()
    bob.directory.addGroupDid(bob.did)
    let envelope = try #require(
      try await alice.service.buildInit(ourDid: alice.did, peerDid: bob.did, reason: .new))
    let body = try #require(try JSONObject(parsing: envelope).optJSONObject("body"))

    let held = try await bob.service.acceptInit(
      ourDid: bob.did, peerDid: alice.did, createdTimeSeconds: Self.now / 1_000, body: body)
    #expect(held == .held)
    #expect(bob.service.heldInitCount == 1)

    // The roster arrives and lists the sender: the held init is applied
    bob.directory.know(bob.did, alice.did)
    try await bob.service.recheckHeldInits(bob.did)

    #expect(bob.service.heldInitCount == 0)
    #expect(try await bob.service.hasSession(ourDid: bob.did, peerDid: alice.did))
  }

  @Test("at most 64 inits are held")
  func heldInitCap() async throws {
    let (alice, bob) = try peers()
    bob.directory.addGroupDid(bob.did)
    let envelope = try #require(
      try await alice.service.buildInit(ourDid: alice.did, peerDid: bob.did, reason: .new))
    let body = try #require(try JSONObject(parsing: envelope).optJSONObject("body"))

    for index in 0..<(AppConstants.Ratchet.maxHeldInits + 5) {
      _ = try await bob.service.acceptInit(
        ourDid: bob.did, peerDid: "did:peer:2.EzPeer\(index)", createdTimeSeconds: Self.now / 1_000,
        body: body)
    }

    #expect(bob.service.heldInitCount == AppConstants.Ratchet.maxHeldInits)
  }

  // MARK: - Rebind of a whistle thread

  /// Alice (the source) holds a session with Bob, and Carol is the peer she is moved to.
  private func rebound() async throws -> (alice: RatchetPeer, bob: RatchetPeer, carol: RatchetPeer)
  {
    let (alice, bob) = try await started()
    let first = try await alice.seal("m-1", to: bob)
    _ = try await bob.receive(first, from: alice)
    let reply = try await bob.seal("r-1", to: alice)
    _ = try await alice.receive(reply, from: bob)
    let carol = try RatchetPeer(did: "did:peer:2.EzCarol", clock: clock, seed: 3)
    return (alice, bob, carol)
  }

  @Test("a rebind moves the pair to the new peer, which then owes its first frame and a resend")
  func rebindMovesThePair() async throws {
    let (alice, bob, carol) = try await rebound()
    // A pair of Alice's with someone else, which a rebind has no business with
    let other = try RatchetPeer(did: "did:peer:2.EzOther", clock: clock, seed: 4)
    _ = try await alice.service.startOutbound(
      ourDid: alice.did, peerDid: other.did,
      bundle: try await other.service.mintBundle(ourDid: other.did))
    let bundle = try await carol.service.mintBundle(ourDid: carol.did)

    let made = try await alice.service.rebindPeer(
      ourDid: alice.did, oldPeerDid: bob.did, newPeerDid: carol.did, bundle: bundle)

    #expect(made)
    let store = alice.storage.ratchet
    #expect(try await store.sessionCount(ourDid: alice.did, peerDid: bob.did) == 0)
    #expect(try await store.getPeer(ourDid: alice.did, peerDid: bob.did) == nil)
    #expect(try await store.sessionCount(ourDid: alice.did, peerDid: carol.did) == 1)
    #expect(try await store.getPeer(ourDid: alice.did, peerDid: carol.did)?.peerIk == bundle.ik)
    let owed = try #require(try await alice.service.owedOf(ourDid: alice.did, peerDid: carol.did))
    #expect(owed.hello)
    #expect(owed.resend)
    // No cut-off: everything not delivered is owed
    #expect(owed.haveUntil == nil)
    #expect(try await alice.service.owedOf(ourDid: alice.did, peerDid: bob.did) == nil)
    #expect(try await store.sessionCount(ourDid: alice.did, peerDid: other.did) == 1)
    #expect(try await !alice.service.hasSession(ourDid: alice.did, peerDid: bob.did))
  }

  @Test(
    "the first frame after a rebind is a pre-key message the new peer opens in a lineage of its own"
  )
  func rebindStartsANewLineage() async throws {
    let (alice, bob, carol) = try await rebound()
    let bundle = try await carol.service.mintBundle(ourDid: carol.did)
    _ = try await alice.service.rebindPeer(
      ourDid: alice.did, oldPeerDid: bob.did, newPeerDid: carol.did, bundle: bundle)

    let hello = try await alice.service.encrypt(
      ourDid: alice.did, peerDid: carol.did,
      plaintext: RatchetWire.innerBytes(
        id: "hello-1", type: RatchetWire.typeHello, body: "{}", createdTime: Self.now))

    #expect(try await carol.receive(hello, from: alice).row?.messageId == "hello-1")
    #expect(try await carol.service.hasSession(ourDid: carol.did, peerDid: alice.did))
    // The old peer holds a session of the old lineage only: it cannot open what leaves for the new
    #expect(try await bob.receive(hello, from: alice).dropReason != nil)
  }

  @Test("a rebind taken a second time keeps the new session and owes nothing twice")
  func rebindTwiceKeepsTheSession() async throws {
    let (alice, bob, carol) = try await rebound()
    let bundle = try await carol.service.mintBundle(ourDid: carol.did)
    #expect(
      try await alice.service.rebindPeer(
        ourDid: alice.did, oldPeerDid: bob.did, newPeerDid: carol.did, bundle: bundle))
    let session = try await alice.storage.ratchet.sessionsOf(ourDid: alice.did, peerDid: carol.did)
    try await alice.service.helloDone(ourDid: alice.did, peerDid: carol.did)
    try await alice.service.resendDone(ourDid: alice.did, peerDid: carol.did)

    let again = try await alice.service.rebindPeer(
      ourDid: alice.did, oldPeerDid: bob.did, newPeerDid: carol.did, bundle: bundle)

    #expect(!again)
    #expect(
      try await alice.storage.ratchet.sessionsOf(ourDid: alice.did, peerDid: carol.did) == session)
    // A hello that was sent is not owed again
    #expect(try await alice.service.owedOf(ourDid: alice.did, peerDid: carol.did) == nil)
  }

  @Test("a rebind that cannot start the new session leaves the old pair as it was")
  func rebindIsAtomic() async throws {
    let (alice, bob, carol) = try await rebound()
    let store = alice.storage.ratchet
    let sessionsBefore = try await store.sessionsOf(ourDid: alice.did, peerDid: bob.did)
    let peerBefore = try #require(try await store.getPeer(ourDid: alice.did, peerDid: bob.did))
    // A low-order identity key: the engine refuses it after the old pair was deleted
    let real = try await carol.service.mintBundle(ourDid: carol.did)
    let refused = PeerBundle(
      ik: Data(repeating: 0, count: 32), otk: Data(repeating: 0, count: 32), kem: real.kem,
      caps: real.caps)

    await #expect(throws: RatchetCryptoError.self) {
      try await alice.service.rebindPeer(
        ourDid: alice.did, oldPeerDid: bob.did, newPeerDid: carol.did, bundle: refused)
    }

    #expect(try await store.sessionsOf(ourDid: alice.did, peerDid: bob.did) == sessionsBefore)
    #expect(try await store.getPeer(ourDid: alice.did, peerDid: bob.did) == peerBefore)
    #expect(try await store.sessionCount(ourDid: alice.did, peerDid: carol.did) == 0)
    #expect(try await store.getPeer(ourDid: alice.did, peerDid: carol.did) == nil)
    // And it still sends on the old session, which the old peer opens
    let frame = try await alice.seal("m-2", to: bob)
    #expect(try await bob.receive(frame, from: alice).row?.messageId == "m-2")
  }

  @Test("a rebind runs the caller's writes in its transaction, after the pair moved")
  func rebindRunsAlongside() async throws {
    let (alice, bob, carol) = try await rebound()
    let bundle = try await carol.service.mintBundle(ourDid: carol.did)
    let store = alice.storage.ratchet
    let (aliceDid, bobDid, carolDid) = (alice.did, bob.did, carol.did)
    let seen = OSAllocatedUnfairLock(initialState: (old: -1, new: -1))

    _ = try await alice.service.rebindPeer(
      ourDid: alice.did, oldPeerDid: bob.did, newPeerDid: carol.did, bundle: bundle,
      alongside: {
        let old = try await store.sessionCount(ourDid: aliceDid, peerDid: bobDid)
        let new = try await store.sessionCount(ourDid: aliceDid, peerDid: carolDid)
        seen.withLock { $0 = (old, new) }
      })

    #expect(seen.withLock { $0.old } == 0)
    #expect(seen.withLock { $0.new } == 1)
  }

  @Test(
    "a rebind whose caller's writes throw leaves the old pair as it was, owes the new peer nothing and announces nothing"
  )
  func rebindAlongsideFailureUndoesTheMove() async throws {
    struct WriteFailed: Error {}
    let (alice, bob, carol) = try await rebound()
    let store = alice.storage.ratchet
    let sessionsBefore = try await store.sessionsOf(ourDid: alice.did, peerDid: bob.did)
    let peerBefore = try #require(try await store.getPeer(ourDid: alice.did, peerDid: bob.did))
    let bundle = try await carol.service.mintBundle(ourDid: carol.did)
    var ready = alice.service.sessionReady.makeAsyncIterator()

    await #expect(throws: WriteFailed.self) {
      try await alice.service.rebindPeer(
        ourDid: alice.did, oldPeerDid: bob.did, newPeerDid: carol.did, bundle: bundle,
        alongside: { throw WriteFailed() })
    }

    #expect(try await store.sessionsOf(ourDid: alice.did, peerDid: bob.did) == sessionsBefore)
    #expect(try await store.getPeer(ourDid: alice.did, peerDid: bob.did) == peerBefore)
    #expect(try await store.sessionCount(ourDid: alice.did, peerDid: carol.did) == 0)
    #expect(try await store.getPeer(ourDid: alice.did, peerDid: carol.did) == nil)
    #expect(try await alice.service.owedOf(ourDid: alice.did, peerDid: carol.did) == nil)
    // A marker behind it: an announcement of the undone session would come first
    _ = try await alice.service.startOutbound(
      ourDid: alice.did, peerDid: "did:peer:2.EzMarker",
      bundle: try await bob.service.mintBundle(ourDid: bob.did))
    #expect(await ready.next() == SessionReady(ourDid: alice.did, peerDid: "did:peer:2.EzMarker"))
  }

  @Test("a rebind announces its session after the commit, and a no-op announces nothing")
  func rebindAnnouncesOnce() async throws {
    let (alice, bob, carol) = try await rebound()
    let bundle = try await carol.service.mintBundle(ourDid: carol.did)
    var ready = alice.service.sessionReady.makeAsyncIterator()

    _ = try await alice.service.rebindPeer(
      ourDid: alice.did, oldPeerDid: bob.did, newPeerDid: carol.did, bundle: bundle)
    _ = try await alice.service.rebindPeer(
      ourDid: alice.did, oldPeerDid: bob.did, newPeerDid: carol.did, bundle: bundle)
    // A marker behind the two: a second nudge from the no-op would come first
    _ = try await alice.service.startOutbound(
      ourDid: alice.did, peerDid: "did:peer:2.EzMarker",
      bundle: try await bob.service.mintBundle(ourDid: bob.did))

    #expect(await ready.next() == SessionReady(ourDid: alice.did, peerDid: carol.did))
    #expect(await ready.next() == SessionReady(ourDid: alice.did, peerDid: "did:peer:2.EzMarker"))
  }

  // MARK: - Restore

  @Test("an init {restored} from the pinned DID with another key says so and owes no resend")
  func restoredInitFromThePinnedDid() async throws {
    let (alice, bob) = try await started()
    let first = try await alice.seal("m-1", to: bob)
    _ = try await bob.receive(first, from: alice)
    bob.directory.know(bob.did, alice.did)

    // Alice's phone is restored: she has no accounts, and tells Bob
    let restored = try RatchetPeer(did: alice.did, clock: clock, seed: 5)
    clock.advance(by: .seconds(60))
    let envelope = try #require(
      try await restored.service.buildInit(
        ourDid: alice.did, peerDid: bob.did, reason: .restored, haveUntil: Self.now - 1_000))
    let body = try #require(try JSONObject(parsing: envelope).optJSONObject("body"))

    let outcome = try await bob.service.acceptInit(
      ourDid: bob.did, peerDid: alice.did, createdTimeSeconds: clock.currentTimeMillis / 1_000,
      body: body)

    #expect(outcome == .acceptedNewKey)
    let owed = try #require(try await bob.service.owedOf(ourDid: bob.did, peerDid: alice.did))
    #expect(!owed.resend)
    #expect(owed.haveUntil == nil)
    // The new session replaced the old ones, and the pinned identity key is the restored one's
    let sessions = try await bob.storage.ratchet.sessionsOf(ourDid: bob.did, peerDid: alice.did)
    #expect(sessions.count == 1)
  }

  @Test("the first frame or init after a silence longer than the mediator keeps is reported once")
  func longSilenceIsReportedOnce() async throws {
    let (alice, bob) = try await started()
    let day: Int64 = 24 * 60 * 60 * 1_000
    _ = try await bob.receive(try await alice.seal("m-1", to: bob), from: alice)
    bob.directory.know(bob.did, alice.did)

    clock.advance(by: .seconds(28 * 24 * 60 * 60))
    _ = try await bob.receive(try await alice.seal("m-2", to: bob), from: alice)
    #expect(bob.directory.returns.isEmpty)

    clock.advance(by: .seconds(32 * 24 * 60 * 60))
    _ = try await bob.receive(try await alice.seal("m-3", to: bob), from: alice)
    _ = try await bob.receive(try await alice.seal("m-4", to: bob), from: alice)
    #expect(bob.directory.returns == [Self.now + 28 * day])

    clock.advance(by: .seconds(35 * 24 * 60 * 60))
    let body = try await newKeyInit(reason: .restored, from: alice, to: bob)
    _ = try await bob.service.acceptInit(
      ourDid: bob.did, peerDid: alice.did,
      createdTimeSeconds: clock.currentTimeMillis / 1_000, body: body)
    #expect(bob.directory.returns == [Self.now + 28 * day, Self.now + 60 * day])
  }

  @Test(
    "a frame that names us as the group's admin is told to the directory before its sender's return is handled"
  )
  func adminMarkComesBeforeTheReturn() async throws {
    let (alice, bob) = try await started()
    _ = try await bob.receive(try await alice.seal("m-1", to: bob), from: alice)
    #expect(bob.directory.told.isEmpty)

    clock.advance(by: .seconds(32 * 24 * 60 * 60))
    let marked = try await alice.service.encrypt(
      ourDid: alice.did, peerDid: bob.did,
      plaintext: RatchetWire.innerBytes(
        id: "m-2", type: RatchetPeer.chatType, body: "{}",
        createdTime: clock.currentTimeMillis, adm: true))
    _ = try await bob.receive(marked, from: alice)

    #expect(bob.directory.told == ["adm \(bob.did) \(alice.did)", "back"])
  }

  /// An `init` of `reason` from a peer whose keys are new, that names `have_until` as a restore does.
  private func newKeyInit(
    reason: InitReason, from alice: RatchetPeer, to bob: RatchetPeer
  ) async throws -> JSONObject {
    let restored = try RatchetPeer(did: alice.did, clock: clock, seed: 5)
    clock.advance(by: .seconds(60))
    let envelope = try #require(
      try await restored.service.buildInit(
        ourDid: alice.did, peerDid: bob.did, reason: reason, haveUntil: Self.now - 1_000))
    var body = try #require(try JSONObject(parsing: envelope).optJSONObject("body"))
    body.put("reason", reason.rawValue)
    body.put("have_until", Self.now - 1_000)
    return body
  }

  @Test(
    "an init of any reason that pins another identity key says so, owes no resend and ignores have_until",
    arguments: [InitReason.restored, .failed, .new])
  func newKeyOfAnyReason(reason: InitReason) async throws {
    let (alice, bob) = try await started()
    _ = try await bob.receive(try await alice.seal("m-1", to: bob), from: alice)
    bob.directory.know(bob.did, alice.did)
    let body = try await newKeyInit(reason: reason, from: alice, to: bob)

    let outcome = try await bob.service.acceptInit(
      ourDid: bob.did, peerDid: alice.did, createdTimeSeconds: clock.currentTimeMillis / 1_000,
      body: body)

    #expect(outcome == .acceptedNewKey)
    #expect(bob.directory.restored == [RatchetPair(ourDid: bob.did, peerDid: alice.did)])
    let owed = try #require(try await bob.service.owedOf(ourDid: bob.did, peerDid: alice.did))
    #expect(!owed.resend)
    #expect(owed.haveUntil == nil)
  }

  @Test("an init from the pinned identity key says nothing, whatever its reason")
  func sameKeyIsQuiet() async throws {
    let (alice, bob) = try await started()
    _ = try await bob.receive(try await alice.seal("m-1", to: bob), from: alice)
    bob.directory.know(bob.did, alice.did)
    clock.advance(by: .seconds(60))
    let envelope = try #require(
      try await alice.service.buildInit(ourDid: alice.did, peerDid: bob.did, reason: .failed))
    let body = try #require(try JSONObject(parsing: envelope).optJSONObject("body"))

    let outcome = try await bob.service.acceptInit(
      ourDid: bob.did, peerDid: alice.did, createdTimeSeconds: clock.currentTimeMillis / 1_000,
      body: body)

    #expect(outcome == .accepted)
    #expect(bob.directory.restored.isEmpty)
    #expect(try await bob.service.owedOf(ourDid: bob.did, peerDid: alice.did)?.resend == true)
  }

  @Test("a new key whose notice cannot be written is not pinned, so the init can come again")
  func newKeyAndNoticeTogether() async throws {
    let (alice, bob) = try await started()
    _ = try await bob.receive(try await alice.seal("m-1", to: bob), from: alice)
    bob.directory.know(bob.did, alice.did)
    let pinnedBefore = try await bob.storage.ratchet.getPeer(ourDid: bob.did, peerDid: alice.did)
    let body = try await newKeyInit(reason: .restored, from: alice, to: bob)
    bob.directory.failRestoredNotice()

    await #expect(throws: FakeRatchetDirectory.RestoreFailed.self) {
      _ = try await bob.service.acceptInit(
        ourDid: bob.did, peerDid: alice.did, createdTimeSeconds: clock.currentTimeMillis / 1_000,
        body: body)
    }

    let after = try await bob.storage.ratchet.getPeer(ourDid: bob.did, peerDid: alice.did)
    #expect(after?.peerIk == pinnedBefore?.peerIk)
    #expect(after?.lastInitTime == pinnedBefore?.lastInitTime)
  }

  @Test("a restore asks every peer it has no session with, and only those")
  func announceRestored() async throws {
    let (alice, bob) = try peers()
    let carol = RatchetPair(ourDid: alice.did, peerDid: "did:peer:2.EzCarol")
    let bobPair = RatchetPair(ourDid: alice.did, peerDid: bob.did)
    alice.directory.setPeers([bobPair, carol])
    alice.directory.setHaveUntil(Self.now - 5)
    let bundle = try await bob.service.mintBundle(ourDid: bob.did)
    _ = try await alice.service.startOutbound(ourDid: alice.did, peerDid: bob.did, bundle: bundle)
    let sessions = RatchetSessionsImpl(
      service: { alice.service }, messages: { FakeMessageRepository() },
      directory: alice.directory, initSender: { fatalError("unused") },
      control: { FakeControlOutboxRepository() }, ownRootNaming: { _ in nil },
      firstWriteHeld: { _ in false },
      firstWriteAsked: { _ in }, introductions: nil)

    await sessions.announceRestored()

    // Alice has a session with Bob; Carol is the one she asks, with what she holds
    let asks = alice.initSender.all
    #expect(asks.map(\.peerDid) == [carol.peerDid])
    #expect(asks.first?.reason == .restored)
    #expect(asks.first?.haveUntil == Self.now - 5)
  }

  private func restoredAsks(_ alice: RatchetPeer, since: Int64) async throws -> Int {
    let carol = RatchetPair(ourDid: alice.did, peerDid: "did:peer:2.EzCarol")
    alice.directory.setPeers([carol], since: since)
    let before = alice.initSender.all.count
    await RatchetSessionsImpl(
      service: { alice.service }, messages: { FakeMessageRepository() },
      directory: alice.directory, initSender: { fatalError("unused") },
      control: { FakeControlOutboxRepository() }, clock: clock, ownRootNaming: { _ in nil },
      firstWriteHeld: { _ in false },
      firstWriteAsked: { _ in }, introductions: nil
    ).announceRestored()
    return alice.initSender.all.count - before
  }

  private func asked(_ alice: RatchetPeer) async throws {
    _ = try await alice.service.buildInit(
      ourDid: alice.did, peerDid: "did:peer:2.EzCarol", reason: .restored)
  }

  @Test("a restore asks an old pair once, and again only after a week")
  func restoreOldPairIsPaced() async throws {
    let (alice, _) = try peers()
    #expect(try await restoredAsks(alice, since: 0) == 1)
    try await asked(alice)

    clock.advance(by: .seconds(11 * 60))
    #expect(try await restoredAsks(alice, since: 0) == 0)

    clock.advance(by: .seconds(7 * 24 * 60 * 60))
    #expect(try await restoredAsks(alice, since: 0) == 1)
  }

  @Test("a restore asks a pair younger than a day again after ten minutes")
  func restoreYoungPairRepeats() async throws {
    let (alice, _) = try peers()
    let since = Self.now - 60 * 60 * 1_000
    #expect(try await restoredAsks(alice, since: since) == 1)
    try await asked(alice)

    #expect(try await restoredAsks(alice, since: since) == 0)
    clock.advance(by: .seconds(11 * 60))
    #expect(try await restoredAsks(alice, since: since) == 1)
  }

  @Test("an init that did not leave counts as not asked, so the next connect asks again")
  func unsentInitIsAskedAgain() async throws {
    let (alice, _) = try peers()
    try await asked(alice)
    #expect(try await restoredAsks(alice, since: 0) == 0)

    try await alice.service.initNotSent(ourDid: alice.did, peerDid: "did:peer:2.EzCarol")

    #expect(try await restoredAsks(alice, since: 0) == 1)
  }
}
