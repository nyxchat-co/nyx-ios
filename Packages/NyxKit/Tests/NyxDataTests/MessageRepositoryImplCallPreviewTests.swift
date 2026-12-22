import NyxCallProtocol
import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxPersistence
import NyxTestSupport
import Testing

@testable import NyxData

/// The newest call as a direct chat's last item in the repository's conversation stream, which
/// the chat list, the archive and the share targets all read.
@Suite(.timeLimit(.minutes(1)))
struct MessageRepositoryImplCallPreviewTests {
  private let harness: MessageHarness

  init() throws {
    harness = try MessageHarness()
  }

  private func chat(_ id: String, isHidden: Bool = false) async throws {
    let me = participant("did:key:zMe", "Me", isCurrentUser: true)
    let ana = participant("did:key:zAna-\(id)", "Ana", isCurrentUser: false)
    try await harness.db.conversations.insertConversations([
      conversationRecord(
        id: id, name: id, participants: [me, ana], timestamp: 1_000, isHidden: isHidden)
    ])
    try await harness.db.messages.insertMessage(
      MessageRecord(
        id: "m-\(id)", wireId: "m-\(id)", conversationId: id, senderId: "did:key:zAna-\(id)",
        content: "See you", timestamp: 1_000, status: "SENT", type: "TEXT"))
  }

  private func call(_ conversation: String, at createdAt: Int64) -> CallLogEntry {
    CallLogEntry(
      callID: "call-\(conversation)-\(createdAt)", conversationID: conversation,
      direction: .incoming, media: [.audio], outcome: .answered, createdAt: createdAt,
      connectedAt: nil, endedAt: nil)
  }

  private func row(_ conversations: [Conversation]?, _ id: String) throws
    -> ChatItemModel.LastMessage?
  {
    let found = try #require(conversations?.first { $0.id == id })
    return ChatItemModel(conversation: found).lastMessage
  }

  @Test(
    "a call over the last message previews as the call, and deleting it brings the message back")
  func callThenGone() async throws {
    try await chat("c1")
    try await harness.db.calls.file(call("c1", at: 5_000))
    var stream = harness.repository.getConversations().makeAsyncIterator()

    let withCall = try await stream.next()
    #expect(try row(withCall, "c1")?.text == L10n.string(.callLogVoice))
    #expect(try row(withCall, "c1")?.icon == .phoneIncoming)

    try await harness.db.calls.deleteLog(conversationID: "c1")

    let withoutCall = try await stream.next()
    #expect(try row(withoutCall, "c1")?.text == "See you")
    #expect(try row(withoutCall, "c1")?.icon == nil)
  }

  @Test("only the newest call of a chat counts, and a hidden chat shows none")
  func newestAndHidden() async throws {
    try await chat("c1")
    try await chat("secret", isHidden: true)
    try await harness.db.calls.file(call("c1", at: 3_000))
    try await harness.db.calls.file(call("c1", at: 5_000))
    try await harness.db.calls.file(call("secret", at: 5_000))

    let listed = try await first(harness.repository.getConversationsIncludingHidden())
    let shown = try await first(harness.repository.getConversations())

    #expect(try row(shown, "c1")?.timestamp.timeIntervalSince1970 == 5)
    #expect(shown?.map(\.id) == ["c1"])
    #expect(listed?.first { $0.id == "secret" }?.lastCall == nil)
  }
}
