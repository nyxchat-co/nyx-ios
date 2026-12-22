import Testing

@testable import NyxDomain

/// `DeferredReceipts`, the in-memory holder for `delivered` receipts that reach this device before
/// the whistle accept binding their sender DID (`docs/protocols/whistles.md`, "Messages, receipts
/// and the ratchet"). nyx-android's `DeferredReceiptsTest`.
///
/// The bounds are the part worth pinning: any DID that knows ours can send receipts, so the holder
/// keeps at most 32 sender DIDs (the least recently deferred goes first) and 256 distinct ids per
/// DID (the earliest stay).
@Suite
struct DeferredReceiptsTests {
  private static let threadDid = "did:peer:2.Ez6LSthread"
  private static let otherDid = "did:peer:2.Ez6LSother"
  private static let messageId = "message-uuid-1"
  private static let otherMessageId = "message-uuid-2"

  private let deferredReceipts = DeferredReceipts()

  private func did(_ index: Int) -> String { "did:peer:2.Ez6LSthread\(index)" }

  @Test("should return the held ids when they are taken for the same DID")
  func takeReturnsHeld() {
    deferredReceipts.defer(Self.threadDid, ids: [Self.messageId, Self.otherMessageId])

    let taken = deferredReceipts.take(Self.threadDid)

    // In the order they were held.
    #expect(taken == [Self.messageId, Self.otherMessageId])
  }

  @Test("should hold ids for each DID apart when several DIDs defer")
  func perDid() {
    deferredReceipts.defer(Self.threadDid, ids: [Self.messageId])
    deferredReceipts.defer(Self.otherDid, ids: [Self.otherMessageId])

    #expect(deferredReceipts.take(Self.otherDid) == [Self.otherMessageId])
    #expect(deferredReceipts.take(Self.threadDid) == [Self.messageId])
  }

  @Test("should hold nothing more for a DID when its ids have been taken")
  func takeOnce() {
    deferredReceipts.defer(Self.threadDid, ids: [Self.messageId])
    _ = deferredReceipts.take(Self.threadDid)

    let second = deferredReceipts.take(Self.threadDid)

    // A replay happens once.
    #expect(second.isEmpty)
    #expect(deferredReceipts.size == 0)
  }

  @Test("should return an empty list when nothing is held for the DID")
  func nothingHeld() {
    deferredReceipts.defer(Self.threadDid, ids: [Self.messageId])

    #expect(deferredReceipts.take(Self.otherDid).isEmpty)
    #expect(deferredReceipts.size == 1)
  }

  @Test("should merge and de-duplicate ids when one DID defers repeatedly")
  func mergeAndDeduplicate() {
    // A receipt redelivered, then a second one for a later message.
    deferredReceipts.defer(Self.threadDid, ids: [Self.messageId, Self.messageId])
    deferredReceipts.defer(Self.threadDid, ids: [Self.messageId, Self.otherMessageId])

    let taken = deferredReceipts.take(Self.threadDid)

    // Each id once, first-held first.
    #expect(taken == [Self.messageId, Self.otherMessageId])
    #expect(deferredReceipts.size == 0)
  }

  @Test("should keep the first 256 distinct ids when one DID defers more")
  func idCap() {
    deferredReceipts.defer(Self.threadDid, ids: (0..<200).map { "id-\($0)" })
    deferredReceipts.defer(Self.threadDid, ids: (200..<300).map { "id-\($0)" })

    let taken = deferredReceipts.take(Self.threadDid)

    // The earliest 256 stay, as the handler keeps the first ids of an oversized receipt.
    #expect(taken == (0..<256).map { "id-\($0)" })
  }

  @Test("should spend none of the id cap on repeats when the cap is near")
  func repeatsNearCap() {
    deferredReceipts.defer(Self.threadDid, ids: (0..<255).map { "id-\($0)" })
    deferredReceipts.defer(Self.threadDid, ids: ["id-0", "id-255", "id-256"])

    let taken = deferredReceipts.take(Self.threadDid)

    // The repeat is folded in and the 256th distinct id is the one that fits.
    #expect(taken == (0..<256).map { "id-\($0)" })
  }

  @Test("should hold only ids inside section 2 when a caller passes others")
  func onlySectionTwoIds() {
    deferredReceipts.defer(
      Self.threadDid, ids: ["", "has space", String(repeating: "a", count: 129), Self.messageId])

    #expect(deferredReceipts.take(Self.threadDid) == [Self.messageId])
  }

  @Test("should hold nothing when no id is usable or the DID is blank")
  func nothingUsable() {
    deferredReceipts.defer(Self.threadDid, ids: [])
    deferredReceipts.defer(Self.threadDid, ids: ["has space"])
    deferredReceipts.defer(" ", ids: [Self.messageId])

    #expect(deferredReceipts.size == 0)
  }

  @Test("should evict the least recently deferred DID when a 33rd DID defers")
  func eviction() {
    // 32 DIDs, the first of them deferred again last.
    for index in 0..<32 { deferredReceipts.defer(did(index), ids: [Self.messageId]) }
    deferredReceipts.defer(did(0), ids: [Self.otherMessageId])

    deferredReceipts.defer(did(32), ids: [Self.messageId])

    // DID 1, now the least recently deferred, is the one that went.
    #expect(deferredReceipts.size == 32)
    #expect(deferredReceipts.take(did(1)).isEmpty)
    #expect(deferredReceipts.take(did(0)) == [Self.messageId, Self.otherMessageId])
    #expect(deferredReceipts.take(did(32)) == [Self.messageId])
  }

  @Test("should count sender DIDs when size is read")
  func size() {
    #expect(deferredReceipts.size == 0)

    deferredReceipts.defer(Self.threadDid, ids: [Self.messageId, Self.otherMessageId])
    deferredReceipts.defer(Self.otherDid, ids: [Self.messageId])

    // Two DIDs, whatever the ids per DID.
    #expect(deferredReceipts.size == 2)
  }

  @Test("should hold nothing when the sender DID is longer than the cap")
  func oversizedDid() {
    let holder = DeferredReceipts()
    let oversized = "did:peer:2." + String(repeating: "E", count: 2_100)

    holder.defer(oversized, ids: ["11111111-1111-4111-8111-111111111111"])

    #expect(holder.size == 0)
    #expect(holder.take(oversized).isEmpty)
  }

  @Test("should tell sender DIDs apart by their code units, as Android's map keys do")
  func codeUnitKeys() {
    // The same text to Swift's canonical equivalence, two keys to Kotlin.
    let composed = "did:peer:2.\u{E9}"
    let decomposed = "did:peer:2.e\u{301}"

    deferredReceipts.defer(composed, ids: [Self.messageId])
    deferredReceipts.defer(decomposed, ids: [Self.otherMessageId])

    #expect(deferredReceipts.size == 2)
    #expect(deferredReceipts.take(decomposed) == [Self.otherMessageId])
    #expect(deferredReceipts.take(composed) == [Self.messageId])
  }
}
