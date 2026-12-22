import NyxFoundation
import NyxLogicTestSupport
import NyxProtocol
import Testing
import os

@testable import NyxDomain

/// `ObserveConversationMediaUseCase`: the media screen's three reads, handed on to the repository
/// with the conversation and the window asked for, and read again when the earliest time in a
/// page comes.
@Suite(.timeLimit(.minutes(1)))
struct ObserveConversationMediaUseCaseTests {
  private struct Repository: ConversationMediaRepository {
    func observeMedia(conversationId: String, now: Int64, limit: Int) -> AsyncThrowingStream<
      ConversationMediaPage<ConversationMediaItem>, any Error
    > {
      TestStreams.of(
        ConversationMediaPage(
          items: [Self.item("media:\(conversationId):\(limit)")], hasMore: limit > 1))
    }

    func observeFiles(conversationId: String, now: Int64, limit: Int) -> AsyncThrowingStream<
      ConversationMediaPage<ConversationMediaItem>, any Error
    > {
      TestStreams.of(
        ConversationMediaPage(
          items: [Self.item("files:\(conversationId):\(limit)")], hasMore: false)
      )
    }

    func observeLinkMessages(conversationId: String, now: Int64, limit: Int) -> AsyncThrowingStream<
      ConversationMediaPage<LinkMessage>, any Error
    > {
      TestStreams.of(
        ConversationMediaPage(
          items: [
            LinkMessage(messageId: "links:\(conversationId):\(limit)", content: "", timestamp: 1)
          ],
          hasMore: true))
    }

    static func item(_ id: String) -> ConversationMediaItem {
      ConversationMediaItem(
        attachment: Attachment(
          id: id, index: 0, kind: .image, mediaType: "image/jpeg", sniffedType: nil, filename: nil,
          size: 1, width: nil, height: nil, durationMs: nil, transferState: .remote,
          transferredBytes: 0, peerFetchState: nil),
        messageId: "m", senderId: "s", messageStatus: .sent, timestamp: 1)
    }
  }

  private let useCase = ObserveConversationMediaUseCase(repository: Repository())

  @Test("the media of a conversation, in the window asked for")
  func media() async throws {
    let page = try #require(try await first(useCase.media(conversationId: "c", limit: 60)))
    #expect(page.items.map(\.attachment.id) == ["media:c:60"])
    #expect(page.hasMore)
  }

  @Test("the files of a conversation, in the window asked for")
  func files() async throws {
    let page = try #require(try await first(useCase.files(conversationId: "c", limit: 40)))
    #expect(page.items.map(\.attachment.id) == ["files:c:40"])
    #expect(!page.hasMore)
  }

  @Test("the messages that may hold links, in the window asked for")
  func linkMessages() async throws {
    let page = try #require(try await first(useCase.linkMessages(conversationId: "c", limit: 40)))
    #expect(page.items.map(\.messageId) == ["links:c:40"])
    #expect(page.hasMore)
  }

  /// A repository that answers each read from `pages`, by the `now` it was asked at, and keeps the
  /// `now` of every read.
  private final class TimedRepository: ConversationMediaRepository {
    private let reads = OSAllocatedUnfairLock(initialState: [Int64]())
    private let pages: @Sendable (Int64) -> ConversationMediaPage<ConversationMediaItem>

    init(pages: @escaping @Sendable (Int64) -> ConversationMediaPage<ConversationMediaItem>) {
      self.pages = pages
    }

    var readAt: [Int64] { reads.withLock { $0 } }

    func observeMedia(conversationId: String, now: Int64, limit: Int) -> AsyncThrowingStream<
      ConversationMediaPage<ConversationMediaItem>, any Error
    > {
      reads.withLock { $0.append(now) }
      return AsyncThrowingStream { continuation in continuation.yield(pages(now)) }
    }

    func observeFiles(conversationId: String, now: Int64, limit: Int) -> AsyncThrowingStream<
      ConversationMediaPage<ConversationMediaItem>, any Error
    > {
      reads.withLock { $0.append(now) }
      return AsyncThrowingStream { continuation in continuation.yield(pages(now)) }
    }

    func observeLinkMessages(conversationId: String, now: Int64, limit: Int)
      -> AsyncThrowingStream<ConversationMediaPage<LinkMessage>, any Error>
    {
      reads.withLock { $0.append(now) }
      let page = pages(now)
      return AsyncThrowingStream { continuation in
        continuation.yield(
          ConversationMediaPage(
            items: page.items.map {
              LinkMessage(
                messageId: $0.messageId, content: "", timestamp: 1, expiresAt: $0.expiresAt)
            }, hasMore: false))
      }
    }
  }

  private static let wallStart: Int64 = 1_000_000

  /// A page that holds the item of a timed message while `now` is before its time.
  private static func timedPages(expiresAt: Int64)
    -> @Sendable (Int64)
    -> ConversationMediaPage<ConversationMediaItem>
  {
    { now in
      var timed = Repository.item("timed")
      timed.expiresAt = expiresAt
      return ConversationMediaPage(items: now < expiresAt ? [timed] : [], hasMore: false)
    }
  }

  @Test("reads again at the time of a message in the page, and the page loses it")
  func readsAgainWhenAMessageExpires() async throws {
    let wall = FixedClock(now: Self.wallStart)
    let sleeper = TestClock()
    let due = Self.wallStart + 90_000
    let repository = TimedRepository(pages: Self.timedPages(expiresAt: due))
    let useCase = ObserveConversationMediaUseCase(
      repository: repository, clock: wall, sleeper: sleeper)
    var pages = useCase.media(conversationId: "c", limit: 10).makeAsyncIterator()

    let first = try #require(try await pages.next())
    #expect(first.items.map(\.messageId) == ["m"])
    #expect(repository.readAt == [Self.wallStart])
    // a wait is a slice of 30 s at most, so a sleep that stopped the timer is caught up
    #expect(await sleeper.waitForSleepers(1))
    #expect(sleeper.nextDeadline == .at(.milliseconds(30_000)))
    wall.now += 30_000
    sleeper.advance(by: .milliseconds(30_000))
    #expect(await sleeper.waitForSleepers(1))
    #expect(repository.readAt == [Self.wallStart])

    wall.now = due
    sleeper.advance(by: .milliseconds(30_000))
    let second = try #require(try await pages.next())

    #expect(second.items.isEmpty)
    #expect(repository.readAt == [Self.wallStart, due])
  }

  @Test("reads the files again at the time of a message too")
  func readsFilesAgain() async throws {
    let wall = FixedClock(now: Self.wallStart)
    let sleeper = TestClock()
    let due = Self.wallStart + 10_000
    let repository = TimedRepository(pages: Self.timedPages(expiresAt: due))
    let useCase = ObserveConversationMediaUseCase(
      repository: repository, clock: wall, sleeper: sleeper)
    var pages = useCase.files(conversationId: "c", limit: 10).makeAsyncIterator()

    #expect(try await pages.next()?.items.count == 1)
    #expect(await sleeper.waitForSleepers(1))
    wall.now = due
    sleeper.advance(by: .milliseconds(10_000))

    #expect(try await pages.next()?.items.count == 0)
    #expect(repository.readAt == [Self.wallStart, due])
  }

  @Test("reads the links again at the time of a message too")
  func readsLinksAgain() async throws {
    let wall = FixedClock(now: Self.wallStart)
    let sleeper = TestClock()
    let due = Self.wallStart + 10_000
    let repository = TimedRepository(pages: Self.timedPages(expiresAt: due))
    let useCase = ObserveConversationMediaUseCase(
      repository: repository, clock: wall, sleeper: sleeper)
    var pages = useCase.linkMessages(conversationId: "c", limit: 10).makeAsyncIterator()

    #expect(try await pages.next()?.items.count == 1)
    #expect(await sleeper.waitForSleepers(1))
    wall.now = due
    sleeper.advance(by: .milliseconds(10_000))

    #expect(try await pages.next()?.items.count == 0)
    #expect(repository.readAt == [Self.wallStart, due])
  }

  @Test("waits for nothing while no message in the page has a time")
  func waitsForNothingWithoutATime() async throws {
    let sleeper = TestClock()
    let repository = TimedRepository(pages: { _ in
      ConversationMediaPage(items: [Repository.item("plain")], hasMore: false)
    })
    let useCase = ObserveConversationMediaUseCase(
      repository: repository, clock: FixedClock(now: Self.wallStart), sleeper: sleeper)
    var pages = useCase.media(conversationId: "c", limit: 10).makeAsyncIterator()

    #expect(try await pages.next()?.items.count == 1)

    #expect(sleeper.sleeperCount == 0)
    #expect(repository.readAt == [Self.wallStart])
  }

  @Test("stops waiting when the caller stops reading")
  func stopsWaitingWhenCancelled() async throws {
    let sleeper = TestClock()
    let repository = TimedRepository(
      pages: Self.timedPages(expiresAt: Self.wallStart + 90_000))
    let useCase = ObserveConversationMediaUseCase(
      repository: repository, clock: FixedClock(now: Self.wallStart), sleeper: sleeper)
    let reading = Task {
      for try await _ in useCase.media(conversationId: "c", limit: 10) {}
    }
    #expect(await sleeper.waitForSleepers(1))

    reading.cancel()

    #expect(await waitUntil { sleeper.sleeperCount == 0 })
  }
}
