import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import FeatureChat

/// Replying from the chat screen: nyx-android's `ChatViewModelTest` "Replies" cases and the ones
/// of its window commits that read a quote's original (`olderQuotedIds`, the jump a quote's tap
/// starts), each under its name, then the cases iOS adds for where a reply is allowed (a whistle
/// thread, a closed one, a group we left).
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ChatViewModelReplyTests {
  private let fixture = ChatFixture()

  /// A text message of Alice's in the chat, as Android's `searchMessage(id, content, timestamp)`.
  private nonisolated static func original(
    _ id: String = "orig", _ content: String = "lunch?", at timestamp: Int64 = 1_000
  ) -> Message {
    Message(
      id: id, conversationId: ChatFixture.conversationId, senderId: ChatFixture.otherDid,
      content: content, timestamp: timestamp, status: .delivered, type: .text)
  }

  private func replyViewModel(_ messages: Message...) async -> ChatViewModel {
    fixture.stubMessages(messages)
    return await fixture.directViewModel()
  }

  @Test("startReply quotes the message's id, sender, kind and text")
  func startReplyQuotesTheMessage() async {
    let vm = await replyViewModel(Self.original())

    vm.startReply("orig")

    #expect(
      vm.state.replyingTo
        == ReplyTo(id: "orig", senderId: ChatFixture.otherDid, kind: .text, text: "lunch?"))
  }

  @Test("startReply cuts a long original to the snippet length")
  func startReplyCutsALongOriginal() async {
    let vm = await replyViewModel(Self.original("orig", String(repeating: "x", count: 500)))

    vm.startReply("orig")

    #expect(vm.state.replyingTo?.text?.utf16.count == ReplyToCodec.maxSnippetCodePoints)
  }

  @Test("startReply ignores a message that is not here and cancelReply drops the reply")
  func startReplyIgnoresAMissingMessage() async {
    let vm = await replyViewModel(Self.original())

    vm.startReply("nope")
    #expect(vm.state.replyingTo == nil)

    vm.startReply("orig")
    #expect(vm.state.replyingTo != nil)
    vm.cancelReply()
    #expect(vm.state.replyingTo == nil)
  }

  @Test("startReply is ignored while searching")
  func startReplyIsIgnoredWhileSearching() async {
    let vm = await replyViewModel(Self.original())
    vm.onSearchStarted()

    vm.startReply("orig")

    #expect(vm.state.replyingTo == nil)
  }

  @Test("a text send carries the reply and clears it")
  func textSendCarriesTheReply() async {
    let vm = await replyViewModel(Self.original())
    vm.startReply("orig")
    vm.updateMessageInput("yes")

    vm.sendMessage()
    #expect(await advanceUntilIdle(vm))

    #expect(fixture.sendMessage.calls.count == 1)
    #expect(fixture.sendMessage.calls.first?.replyTo?.id == "orig")
    #expect(vm.state.replyingTo == nil)
  }

  @Test("a send with no reply picked carries none")
  func sendWithNoReplyCarriesNone() async {
    let vm = await replyViewModel(Self.original())
    vm.updateMessageInput("hi")

    vm.sendMessage()
    #expect(await advanceUntilIdle(vm))

    #expect(fixture.sendMessage.calls.count == 1)
    #expect(fixture.sendMessage.calls.first?.replyTo == nil)
  }

  @Test(
    "a quote of an original older than the window can be tapped and jumps to it, a deleted one cannot"
  )
  func quoteOfAnOriginalOlderThanTheWindow() async {
    var all = (1...1_000).map { Self.original("m\($0)", "text \($0)", at: Int64($0) * 1_000) }
    all[899].replyTo = ReplyTo(
      id: "m100", senderId: ChatFixture.otherDid, kind: .text, text: "text 100")
    all[900].replyTo = ReplyTo(
      id: "gone", senderId: ChatFixture.otherDid, kind: .text, text: "deleted text")
    let history = all
    fixture.stubHistory(history)
    fixture.messageRepository.stub {
      $0.resolveQuoted = { _, refs in
        var found: [MessageRef: String] = [:]
        for ref in refs {
          if let stored = history.first(where: { $0.ref == ref }) { found[ref] = stored.id }
        }
        return found
      }
      $0.positionOf = { _, messageId in history.count - (Int(messageId.dropFirst()) ?? 0) }
    }
    stubDirectConversation()
    let vm = await fixture.loadedViewModel()
    #expect(await advanceUntilIdle(vm))

    // The same rows the screen builds from this state: the quote is available only for the
    // stored original
    let m100 = MessageRef(senderId: ChatFixture.otherDid, wireId: "m100")
    #expect(vm.state.olderQuoted == [m100: "m100"])
    let rows = buildChatRows(
      messages: vm.state.sortedMessages, currentUserDid: ChatFixture.ownDid,
      olderQuoted: vm.state.olderQuoted)
    let quotes = rows.compactMap { row -> (String, QuoteUi)? in
      if case .message(let message) = row, let quote = message.quote {
        (message.id, quote)
      } else {
        nil
      }
    }
    let tappable = quotes.first { $0.0 == "m900" }?.1
    let deleted = quotes.first { $0.0 == "m901" }?.1
    #expect(tappable?.available == true)
    #expect(deleted?.available == false)

    // The tap goes through the quote's target id into the jump
    vm.jumpToMessage(tappable?.targetId ?? "")
    #expect(await advanceUntilIdle(vm))
    #expect(vm.state.scrollToMessageId == "m100")
    #expect(vm.state.messages.contains { $0.id == "m100" })
  }

  @Test("each tap on a quote is a new jump, and the screen handing a target over again is not")
  func eachQuoteTapBumpsTheJumpTicket() async {
    let vm = await replyViewModel(Self.original())

    // A jump the screen makes on its own (a link into the chat, a re-appear) keeps the ticket
    vm.jumpToMessage("orig")
    #expect(vm.state.scrollToMessageId == "orig")
    #expect(vm.state.scrollJumpTicket == 0)

    // A tap on a quote bumps it, also for the original the list has scrolled to already
    vm.clearScrollToMessage()
    vm.jumpToMessage("orig", repeatable: true)
    #expect(vm.state.scrollToMessageId == "orig")
    #expect(vm.state.scrollJumpTicket == 1)
    vm.clearScrollToMessage()
    vm.jumpToMessage("orig", repeatable: true)
    #expect(vm.state.scrollJumpTicket == 2)
  }

  @Test("a repeatable jump to an older original bumps the ticket when the window has landed")
  func aRepeatableJumpToAnOlderOriginalBumpsTheTicketOnLanding() async {
    let history = (1...1_000).map { Self.original("m\($0)", "text \($0)", at: Int64($0) * 1_000) }
    fixture.stubHistory(history)
    fixture.messageRepository.stub {
      $0.positionOf = { _, messageId in history.count - (Int(messageId.dropFirst()) ?? 0) }
    }
    stubDirectConversation()
    let vm = await fixture.loadedViewModel()
    #expect(await advanceUntilIdle(vm))

    vm.jumpToMessage("m100", repeatable: true)
    #expect(await advanceUntilIdle(vm))

    #expect(vm.state.scrollToMessageId == "m100")
    #expect(vm.state.scrollJumpTicket == 1)
  }

  @Test("the originals older than the window are looked up once for the same ids")
  func olderOriginalsAreLookedUpOncePerSetOfIds() async {
    var all = (1...300).map { Self.original("m\($0)", "text \($0)", at: Int64($0) * 1_000) }
    all[299].replyTo = ReplyTo(id: "m5", senderId: ChatFixture.otherDid, kind: .text)
    fixture.stubHistory(all)
    stubDirectConversation()
    let vm = await fixture.loadedViewModel()

    // A later value of the same window asks for the same ids
    fixture.messageRepository.stub { $0.getMessageWindow = { _, _ in TestStreams.of() } }
    #expect(await advanceUntilIdle(vm))

    let lookups = fixture.messageRepository.calls.filter {
      if case .resolveQuoted = $0 { true } else { false }
    }
    #expect(lookups.count == 1)
  }

  // MARK: Where a reply is allowed

  /// A loaded view model over a whistle thread in `status` that holds one message of the
  /// organisation's.
  private func whistleViewModel(_ status: ConversationStatus) async -> ChatViewModel {
    var whistle = ChatFixture.testConversation()
    whistle.type = .whistle
    whistle.status = status
    whistle.orgId = "org_demo"
    fixture.stubConversation(whistle)
    fixture.stubMessages([Self.original()])
    return await fixture.loadedViewModel()
  }

  @Test("a reply can start in an active whistle thread")
  func replyInAnActiveWhistle() async {
    let vm = await whistleViewModel(.active)

    vm.startReply("orig")

    #expect(vm.state.replyingTo?.id == "orig")
  }

  @Test("no reply starts in a closed whistle thread or a pending one")
  func noReplyInAClosedOrPendingWhistle() async {
    for status in [ConversationStatus.closed, .pending] {
      let vm = await whistleViewModel(status)

      vm.startReply("orig")

      #expect(vm.state.replyingTo == nil, "a \(status) whistle")
    }
  }

  @Test("no reply starts in a group we left")
  func noReplyInAGroupWeLeft() async {
    var left = ChatFixture.groupConversation()
    left.status = .closed
    fixture.stubConversation(left)
    fixture.stubMessages([Self.original()])
    let vm = await fixture.loadedViewModel()

    vm.startReply("orig")

    #expect(vm.state.replyingTo == nil)
  }

  @Test("a system row is not quoted")
  func aSystemRowIsNotQuoted() async {
    var system = Self.original("sys", "Messages are end-to-end encrypted")
    system.type = .system
    let vm = await replyViewModel(system)

    vm.startReply("sys")

    #expect(vm.state.replyingTo == nil)
  }

  private func stubDirectConversation() {
    fixture.stubConversation(ChatFixture.didConversation())
  }
}
