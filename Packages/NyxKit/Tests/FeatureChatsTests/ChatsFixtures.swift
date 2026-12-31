import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxTestSupport
import Testing
import os

@testable import FeatureChats

/// The data of nyx-android's `ChatsViewModelTest`: a direct chat with Alice, pinned with two
/// unread; the group "Team Chat" with Bob and Charlie; and a direct chat with John, one unread.
enum ChatsTestData {
  static let now: Int64 = 1_700_000_000_000

  static let testConversations: [Conversation] = [
    // Direct conversation - Alice
    Conversation(
      id: "1",
      name: nil,
      participants: [
        participant("current", "Current User", isCurrentUser: true),
        participant("alice", "Alice Johnson"),
      ],
      lastMessage: message("1", "Hello there!", now - 1000),
      unreadCount: 2,
      isPinned: true,
      createdAt: now - 86_400_000,
      updatedAt: now - 1000,
      type: .direct,
      status: .active,
      avatarUrl: nil
    ),
    // Group conversation - Team
    Conversation(
      id: "2",
      name: "Team Chat",
      participants: [
        participant("current", "Current User", isCurrentUser: true),
        participant("bob", "Bob Smith"),
        participant("charlie", "Charlie Brown"),
      ],
      lastMessage: message("2", "Meeting at 3pm", now - 3_600_000),
      unreadCount: 0,
      isPinned: false,
      createdAt: now - 172_800_000,
      updatedAt: now - 3_600_000,
      type: .group,
      status: .active,
      avatarUrl: nil
    ),
    // Direct conversation - John
    Conversation(
      id: "3",
      name: nil,
      participants: [
        participant("current", "Current User", isCurrentUser: true),
        participant("john", "John Doe"),
      ],
      lastMessage: message("3", "See you tomorrow", now - 7_200_000),
      unreadCount: 1,
      isPinned: false,
      createdAt: now - 259_200_000,
      updatedAt: now - 7_200_000,
      type: .direct,
      status: .active,
      avatarUrl: nil
    ),
  ]

  static func user(_ displayName: String) -> User {
    User(displayName: displayName, avatar: nil, biometricsEnabled: false)
  }

  /// `createMockConversation`: a direct chat with no participants.
  static func mockConversation(_ id: String, _ name: String) -> Conversation {
    Conversation(
      id: id, name: name, participants: [], lastMessage: nil, unreadCount: 0, isPinned: false,
      createdAt: now, updatedAt: now, type: .direct, status: .active,
      avatarUrl: nil)
  }

  static func contact(_ userId: String, _ displayName: String) -> RecentContact {
    RecentContact(
      userId: userId, conversationId: "chat-\(userId)", displayName: displayName, avatarUrl: nil,
      lastContactedAt: now)
  }

  static func searchResult(_ messageId: String, in conversationId: String) -> MessageSearchResult {
    MessageSearchResult(
      messageId: messageId, conversationId: conversationId, conversationName: "Team Chat",
      conversationAvatarUrl: nil, conversationType: .group, senderName: "Bob Smith",
      senderId: "bob", messageContent: "Meeting at the station", timestamp: now,
      isFromCurrentUser: false)
  }

  static func participant(_ id: String, _ name: String, isCurrentUser: Bool = false)
    -> Participant
  {
    Participant(
      userId: id, displayName: name, avatarUrl: nil, role: isCurrentUser ? .owner : .member,
      joinedAt: now - 86_400_000, isCurrentUser: isCurrentUser)
  }

  static func message(_ conversationId: String, _ content: String, _ timestamp: Int64) -> Message {
    Message(
      id: "msg_\(conversationId)", conversationId: conversationId, senderId: "current",
      content: content, timestamp: timestamp, status: .delivered, type: .text)
  }

  /// A message search's stream of `results`, then its end: `flowOf(results)`.
  static func messageStream(_ results: [MessageSearchResult]) -> AsyncThrowingStream<
    [MessageSearchResult], any Error
  > {
    AsyncThrowingStream { continuation in
      continuation.yield(results)
      continuation.finish()
    }
  }

  /// A stream of `elements` that then fails with `error`.
  static func stream<Element: Sendable>(_ elements: Element..., thenThrowing error: any Error)
    -> AsyncThrowingStream<Element, any Error>
  {
    AsyncThrowingStream { continuation in
      for element in elements { continuation.yield(element) }
      continuation.finish(throwing: error)
    }
  }
}

/// A stream that does not end until its collector goes, as a Room flow does, and that records
/// when it ends.
final class OpenStream<Element: Sendable>: Sendable {
  let stream: AsyncThrowingStream<Element, any Error>
  /// Kept, and never finished, so the stream stays open.
  private let continuation: AsyncThrowingStream<Element, any Error>.Continuation
  private let ended = OSAllocatedUnfairLock(initialState: false)

  init(_ elements: Element...) {
    (stream, continuation) = AsyncThrowingStream.makeStream(of: Element.self)
    for element in elements { continuation.yield(element) }
    let ended = ended
    continuation.onTermination = { _ in ended.withLock { $0 = true } }
  }

  /// Whether its collector has gone.
  var hasEnded: Bool { ended.withLock { $0 } }
}

/// The use cases a `ChatsViewModel` takes, stubbed as `setupSuccessfulMocks` stubs nyx-android's
/// mocks: the user "Test User", the three test conversations, and no recent contacts, people,
/// messages, left members or removed groups. The filter is the real use case, which Android
/// mocks to give what the real one gives.
@MainActor
struct ChatsFixture {
  let getUserProfile = StubNoParamsUseCase(
    GetUserProfileUseCase.Result.success(ChatsTestData.user("Test User")))
  let getConversations = StubNoParamsUseCase<AsyncThrowingStream<[Conversation], any Error>>(
    answer: { TestStreams.of(ChatsTestData.testConversations) })
  let getRecentContacts = StubNoParamsUseCase<AsyncThrowingStream<[RecentContact], any Error>>(
    answer: { TestStreams.of([RecentContact]()) })
  let searchPeople = StubUseCase<
    SearchPeopleUseCase.Params, AsyncThrowingStream<[RecentContact], any Error>
  >(answer: { _ in TestStreams.of([RecentContact]()) })
  let searchMessages = StubUseCase<
    SearchMessagesUseCase.Params, AsyncThrowingStream<[MessageSearchResult], any Error>
  >(answer: { _ in ChatsTestData.messageStream([]) })
  /// What the list's selection runs over: its deletes, bulk writes and PIN step-up.
  let rig = SelectionTestRig()
  /// Whether a query is the secret code: no query is, until a test says so.
  let matchHiddenCode = StubUseCase<String, Bool>(false)
  /// What the note to self is opened over.
  let messageRepository = FakeMessageRepository()
  let hiddenReveal = HiddenReveal()
  let getConversationForContact = StubUseCase<String, Conversation?>(nil)
  let getLeftGroupMemberNames = StubNoParamsUseCase<
    AsyncThrowingStream<[String: [String: String]], any Error>
  >(answer: { TestStreams.of([String: [String: String]]()) })
  let getGroupsWeWereRemovedFrom = StubNoParamsUseCase<
    AsyncThrowingStream<Set<String>, any Error>
  >(answer: { TestStreams.of(Set<String>()) })
  let clock = TestClock()
  let errorHandler = RecordingErrorHandler()
  /// The history owed to a linked device, none unless a test sets one.
  var owedHistory: (any HistoryWatching)?

  var deleteConversation:
    StubUseCase<DeleteConversationUseCase.Params, DeleteConversationUseCase.Result>
  {
    rig.deleteConversation
  }

  /// Answers every call for the conversations with `conversations`.
  func stubConversations(_ conversations: [Conversation]) {
    getConversations.stub(answer: { TestStreams.of(conversations) })
  }

  /// A view model over the stubs, not yet on screen: Android's `createViewModel()` before its
  /// `init` has run a job.
  func makeViewModel() -> ChatsViewModel {
    makeViewModel(selection: rig.selection())
  }

  func makeViewModel(selection: ConversationSelection) -> ChatsViewModel {
    let filter = FilterConversationsUseCase()
    return ChatsViewModel(
      getUserProfileUseCase: getUserProfile,
      getConversationsUseCase: getConversations,
      filterConversationsUseCase: filter,
      searchConversationsUseCase: SearchConversationsUseCase(filterConversationsUseCase: filter),
      getRecentContactsUseCase: getRecentContacts,
      searchPeopleUseCase: searchPeople,
      searchMessagesUseCase: searchMessages,
      matchHiddenCodeUseCase: matchHiddenCode,
      openNoteToSelfUseCase: OpenNoteToSelfUseCase(messageRepository: messageRepository),
      hiddenReveal: hiddenReveal,
      selection: selection,
      getConversationForContactUseCase: getConversationForContact,
      getLeftGroupMemberNamesUseCase: getLeftGroupMemberNames,
      getGroupsWeWereRemovedFromUseCase: getGroupsWeWereRemovedFrom,
      owedHistory: owedHistory,
      clock: clock,
      globalErrorHandler: errorHandler
    )
  }

  /// A view model whose screen has appeared and loaded: Android's `createViewModel()` and
  /// `advanceUntilIdle()`, as Android loads in `init`, the first query's debounce run out.
  func loadedViewModel() async -> ChatsViewModel {
    let viewModel = makeViewModel()
    viewModel.onAppear()
    await advanceUntilIdle(viewModel, clock: clock)
    return viewModel
  }

  /// Android's `testScheduler.advanceTimeBy(300L)` and `advanceUntilIdle()`: the jobs run up to
  /// the debounce, which then runs out. `parkedJobs` are the jobs that stay on a stream left open.
  func settleQuery(_ viewModel: ChatsViewModel, parkedJobs: Int = 0) async {
    await runCurrent(viewModel, clock: clock, parkedJobs: parkedJobs)
    clock.advance(by: ChatsViewModel.searchDebounceDelay)
    await advanceUntilIdle(viewModel, clock: clock, parkedJobs: parkedJobs)
  }
}

/// Every event a view model sends from the moment the log is made: Android's verified
/// `NavigationHandler` and `GlobalModalManager`. The log ends when the view model goes, which
/// finishes its events.
@MainActor
final class ChatsEventLog {
  private(set) var events: [ChatsEvent] = []
  private(set) var isFinished = false

  init(_ viewModel: ChatsViewModel) {
    let stream = viewModel.events
    Task { @MainActor in
      for await event in stream {
        self.events.append(event)
      }
      self.isFinished = true
    }
  }

  /// Waits for the log to end, after the test has let the view model go.
  func waitForEnd() async -> Bool {
    await waitUntil { isFinished }
  }
}

/// The Chats tab: nyx-android's `ChatsViewModelTest`, case for case, with the same names.
///
/// Android verifies its navigation handler and modal manager; these read the events, letting the
/// view model go so the log has every event it sent. Android runs the filter use case as a mock
/// stubbed with what the real one returns; these run the real one. Android's
/// `advanceTimeBy(300L)` is `TestClock.advance(by:)`, after `runCurrent` has let the debounce go to
/// sleep. The cases after Android's pin what the port adds: the start at the first appearance, the
/// debounce and the restart of a search, the message search, the events, the sheets, and each
/// failure and cancellation of a job.
