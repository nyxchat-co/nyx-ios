import NyxFoundation
import Testing
import os

@testable import NyxDomain

/// `PendingShareStore`: nyx-android's `PendingShareStoreTest`, case for case, under its names,
/// and the cases of iOS's `onDropped`. Android's `awaitingTarget.first()` is `awaitingTarget` read
/// for its first element here.
@Suite(.timeLimit(.minutes(1)))
struct PendingShareStoreTests {
  private let clock = ManualClock(wallMillis: 0)
  private let dropped = Dropped()
  private let store: PendingShareStore
  private let content = SharedContent(media: ["nyx-pick://media/1"], text: "hi")

  /// The content `onDropped` was called with, in order.
  final class Dropped: Sendable {
    private let contents = OSAllocatedUnfairLock(initialState: [SharedContent]())
    var all: [SharedContent] { contents.withLock { $0 } }
    func add(_ content: SharedContent) { contents.withLock { $0.append(content) } }
  }

  init() {
    let dropped = dropped
    store = PendingShareStore(clock: clock, onDropped: { dropped.add($0) })
  }

  private func awaiting() async -> SharedContent? {
    var iterator = store.awaitingTarget.makeAsyncIterator()
    return await iterator.next() ?? nil
  }

  @Test("should hold an offered share until a conversation is picked")
  func holdsUntilPicked() async {
    #expect(await awaiting() == nil)

    store.offer(content)

    #expect(await awaiting() == content)
  }

  @Test("should hand the share to the chosen conversation once")
  func handsOverOnce() async {
    store.offer(content)

    #expect(store.chooseTarget(content, "c1"))

    #expect(await awaiting() == nil, "no longer awaiting a target")
    #expect(store.claim("c2") == nil, "another chat gets nothing")
    #expect(store.claim("c1") == content)
    #expect(store.claim("c1") == nil, "the claim empties the store")
    #expect(dropped.all.isEmpty, "a successful claim drops nothing")
  }

  @Test("should not hand a share to a chat before one was chosen")
  func notBeforeChosen() async {
    store.offer(content)

    #expect(store.claim("c1") == nil)
    #expect(await awaiting() == content)
  }

  @Test("should drop the share when the user backs out")
  func dropsOnCancel() async {
    store.offer(content)

    store.cancel()

    #expect(await awaiting() == nil)
    #expect(!store.chooseTarget(content, "c1"))
    #expect(dropped.all == [content])
  }

  @Test("should replace a waiting share with a newer one")
  func newerReplaces() {
    let newer = SharedContent(text: "newer")
    store.offer(content)

    store.offer(newer)
    _ = store.chooseTarget(newer, "c1")

    #expect(store.claim("c1") == newer)
    #expect(dropped.all == [content])
  }

  @Test("should refuse a second pick of the same share")
  func refusesSecondPick() {
    store.offer(content)
    _ = store.chooseTarget(content, "c1")

    #expect(!store.chooseTarget(content, "c2"))
  }

  @Test("should forget a pick whose chat never claimed it")
  func forgetsAStalePick() {
    store.offer(content)
    _ = store.chooseTarget(content, "c1")

    clock.advance(by: .seconds(60))

    #expect(store.claim("c1") == nil)
    #expect(store.claim("c1") == nil)
    #expect(dropped.all == [content], "the late claim hands the copies back, once")
  }

  @Test("should drop a share nobody placed for ten minutes at the next pick")
  func dropsAnUnplacedShare() async {
    store.offer(content)

    clock.advance(by: .seconds(601))

    #expect(!store.chooseTarget(content, "c1"))
    #expect(await awaiting() == nil)
    #expect(dropped.all == [content])
  }

  @Test("should still place a share within ten minutes")
  func placesWithinTenMinutes() {
    store.offer(content)

    clock.advance(by: .seconds(500))

    #expect(store.chooseTarget(content, "c1"))
    #expect(store.claim("c1") == content)
  }

  @Test("should replace an expired chosen target with a new offer")
  func replacesAnExpiredPick() async {
    store.offer(content)
    _ = store.chooseTarget(content, "c1")
    clock.advance(by: .seconds(60))
    let newer = SharedContent(text: "newer")

    store.offer(newer)

    #expect(await awaiting() == newer)
    #expect(store.claim("c1") == nil)
    #expect(dropped.all == [content], "the replaced share is handed back")
  }

  @Test("isAwaitingTarget is read at once and does not expire on a read")
  func isAwaitingTargetReadsAtOnce() {
    #expect(!store.isAwaitingTarget)
    store.offer(content)
    #expect(store.isAwaitingTarget)

    clock.advance(by: .seconds(601))

    #expect(store.isAwaitingTarget, "Android's flow has no expiry on read")
    _ = store.chooseTarget(content, "c1")
    #expect(!store.isAwaitingTarget)
  }

  @Test("a stream starts with the current value and yields only changes")
  func streamYieldsChanges() async {
    store.offer(content)
    var iterator = store.awaitingTarget.makeAsyncIterator()

    let first = await iterator.next()
    #expect(first == .some(content))

    _ = store.chooseTarget(content, "c1")

    let second = await iterator.next()
    #expect(second == .some(nil), "the share leaving is the next change, and nothing came between")
  }

  @Test("a share that is offered, picked and cancelled hands the copies back once")
  func cancelAfterPickDropsOnce() {
    store.offer(content)
    _ = store.chooseTarget(content, "c1")

    store.cancel()
    store.cancel()

    #expect(dropped.all == [content])
    #expect(store.claim("c1") == nil)
  }

  @Test("a pick is for the share the picker showed, with the text as it was left there")
  func pickCarriesTheEditedText() {
    store.offer(content)

    #expect(!store.chooseTarget(SharedContent(text: "older"), "c1"))
    #expect(store.chooseTarget(content, "c1", text: ""))

    #expect(store.claim("c1") == SharedContent(media: content.media))
  }

  @Test("a share taken to be sent waits again only when nothing came since")
  func takenShareIsPutBack() async throws {
    store.offer(content)
    let first = try #require(store.take(content))
    #expect(store.take(content) == nil, "taken once")

    store.putBack(content, ticket: first)
    #expect(await awaiting() == content)

    let second = try #require(store.take(content))
    store.cancel()
    store.putBack(content, ticket: second)

    #expect(await awaiting() == nil, "a lock or a back since the take wins")
    #expect(dropped.all == [content])
  }

  @Test("the string form carries counts only")
  func stringFormCarriesCounts() {
    let secret = SharedContent(
      media: ["nyx-pick://media/secret.jpg"], documents: ["nyx-pick://doc/secret.pdf"],
      text: "secret text")

    #expect(secret.description == "SharedContent(media=1, documents=1, hasText=true)")
    #expect(!"\(secret)".contains("secret"))
    #expect(!String(reflecting: secret).contains("secret"))
  }

  @Test("an empty share is empty, and a text-only one is not")
  func isEmpty() {
    #expect(SharedContent().isEmpty)
    #expect(SharedContent(text: "").isEmpty)
    #expect(!SharedContent(text: "x").isEmpty)
    #expect(!SharedContent(media: ["a"]).isEmpty)
  }
}
