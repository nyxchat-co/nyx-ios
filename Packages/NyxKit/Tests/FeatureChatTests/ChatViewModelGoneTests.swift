import NyxDomain
import NyxL10n
import NyxTestSupport
import Testing

@testable import FeatureChat

/// The other side deletes the chat that is open: the chat closes with a line, or, when a screen
/// covers it, when it is on screen again; a PENDING chat folded into its live twin is not a
/// deletion.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ChatViewModelGoneTests {
  private let fixture = ChatFixture()

  /// A chat on screen over a stream the test feeds, and the stream's end that deletes it.
  private func opened(_ conversation: Conversation) async -> (
    ChatViewModel, AsyncThrowingStream<Conversation?, any Error>.Continuation
  ) {
    let (stream, continuation) = AsyncThrowingStream.makeStream(
      of: Conversation?.self, throwing: (any Error).self)
    fixture.getConversationById.stub(stream)
    let vm = fixture.makeViewModel()
    vm.onAppear()
    continuation.yield(conversation)
    #expect(await waitUntil { vm.state.conversation != nil })
    return (vm, continuation)
  }

  private func pending() -> Conversation {
    var conversation = ChatFixture.testConversation()
    conversation.status = .pending
    return conversation
  }

  @Test("a chat on screen closes with the no-longer-available line")
  func closesWithTheLine() async {
    let (vm, feed) = await opened(ChatFixture.testConversation())
    var events = vm.events.makeAsyncIterator()
    var lines = vm.transientMessages.makeAsyncIterator()

    feed.yield(nil)

    #expect(await events.next() == .navigateBack)
    #expect(await lines.next() == .chatNoLongerAvailable)
  }

  @Test("a chat under another screen keeps the news until it is on screen again, once")
  func keepsTheNewsWhileCovered() async {
    let (vm, feed) = await opened(ChatFixture.testConversation())
    vm.onScreenShown(false)

    feed.yield(nil)

    #expect(await waitUntil { vm.state.conversation == nil })
    #expect(vm.takeGoneWhileCovered())
    #expect(!vm.takeGoneWhileCovered())
  }

  @Test("a pending chat folded into its live twin opens the twin, with no line")
  func foldedChatOpensTheTwin() async {
    let (vm, feed) = await opened(pending())
    var twin = ChatFixture.testConversation()
    twin.id = "live-twin"
    vm.findChatWith = { _ in twin }
    var events = vm.events.makeAsyncIterator()

    feed.yield(nil)

    #expect(await events.next() == .openTakenOverChat(conversationId: "live-twin"))
  }

  @Test("a pending chat with no twin is a deletion, like any other")
  func pendingWithoutATwinIsGone() async {
    let (vm, feed) = await opened(pending())
    vm.findChatWith = { _ in nil }
    var events = vm.events.makeAsyncIterator()

    feed.yield(nil)

    #expect(await events.next() == .navigateBack)
  }

  @Test("a folded chat under another screen hands the twin over on return")
  func foldedChatWhileCovered() async {
    let (vm, feed) = await opened(pending())
    var twin = ChatFixture.testConversation()
    twin.id = "live-twin"
    vm.findChatWith = { _ in twin }
    vm.onScreenShown(false)

    feed.yield(nil)

    #expect(await waitUntil { vm.takeTakenOverWhileCovered() == "live-twin" })
    #expect(!vm.takeGoneWhileCovered())
  }
}
