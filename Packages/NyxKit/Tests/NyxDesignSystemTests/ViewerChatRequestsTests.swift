import Testing

@testable import NyxDesignSystem

/// The chat's one attempt at what the viewer asked for: it never leaves the request behind.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ViewerChatRequestsTests {
  private let requests = ViewerChatRequests()
  private let reply = ViewerChatRequest(conversationId: "c1", messageId: "m1", action: .reply)

  @Test("should take a reply it cannot start, so it does not fire in a later visit")
  func takesAReplyItCannotStart() async {
    var started: [String] = []
    requests.post(reply)

    await requests.serve(
      reply, jumpTo: { _ in }, messageHeld: { true }, canReply: { false },
      startReply: { started.append($0) })

    #expect(requests.pending == nil)
    #expect(started.isEmpty)
  }

  @Test("should wait for the message to reach the chat, then start the reply")
  func waitsForTheMessage() async {
    var jumps: [String] = []
    var started: [String] = []
    var polls = 0
    requests.post(reply)

    await requests.serve(
      reply, jumpTo: { jumps.append($0) },
      messageHeld: {
        polls += 1
        return polls > 2
      }, canReply: { true }, startReply: { started.append($0) })

    #expect(jumps == ["m1"])
    #expect(started == ["m1"])
    #expect(requests.pending == nil)
  }

  @Test("should take the request when the chat leaves while it waits for the message")
  func takesWhenTheChatLeaves() async {
    var started: [String] = []
    requests.post(reply)

    let attempt = Task { @MainActor in
      await requests.serve(
        reply, jumpTo: { _ in }, messageHeld: { false }, canReply: { true },
        startReply: { started.append($0) })
    }
    attempt.cancel()
    await attempt.value

    #expect(requests.pending == nil)
    #expect(started.isEmpty)
  }
}
