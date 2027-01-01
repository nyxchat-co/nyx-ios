import Foundation
import NyxDomain
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// What the blob lane reads of a whistle thread: our own DID, the organisation, and whether the
/// whistle is open.
@Suite(.timeLimit(.minutes(1)))
struct WhistleThreadsImplTests {
  static let own = "did:peer:2.EzOwnWhistle"
  static let organisation = "did:peer:2.EzOrganisation"

  let storage: TestDatabase

  init() throws {
    storage = try TestDatabase()
  }

  private func threads() -> WhistleThreadsImpl {
    let store = storage.conversations
    return WhistleThreadsImpl(conversationStore: { store })
  }

  private func insert(
    type: ConversationType = .whistle, status: ConversationStatus = .active,
    participants: [Participant]
  ) async throws {
    try await storage.conversations.insertConversation(
      conversationRecord(id: "c-1", type: type, status: status, participants: participants))
  }

  @Test("should name the own DID, the organisation and that the whistle is open")
  func openThread() async throws {
    try await insert(participants: [
      participant(Self.own, "Me", isCurrentUser: true),
      participant(Self.organisation, "Org", isCurrentUser: false),
    ])

    let thread = try await threads().thread(conversationId: "c-1")

    #expect(
      thread == WhistleThread(whistleDid: Self.own, organisation: Self.organisation, isOpen: true))
  }

  @Test("should say a closed whistle is not open")
  func closedThread() async throws {
    try await insert(
      status: .closed,
      participants: [
        participant(Self.own, "Me", isCurrentUser: true),
        participant(Self.organisation, "Org", isCurrentUser: false),
      ])

    #expect(try await threads().thread(conversationId: "c-1")?.isOpen == false)
  }

  @Test("should have no thread for a conversation that is not a whistle, or is gone")
  func notAWhistle() async throws {
    try await insert(
      type: .direct,
      participants: [
        participant(Self.own, "Me", isCurrentUser: true),
        participant(Self.organisation, "Sara", isCurrentUser: false),
      ])

    #expect(try await threads().thread(conversationId: "c-1") == nil)
    #expect(try await threads().thread(conversationId: "gone") == nil)
  }

  @Test(
    "should have no organisation when the other participant is blank or is the own DID",
    arguments: ["", "  ", WhistleThreadsImplTests.own])
  func noOrganisation(other: String) async throws {
    try await insert(participants: [
      participant(Self.own, "Me", isCurrentUser: true),
      participant(other, "Org", isCurrentUser: false),
    ])

    let thread = try #require(try await threads().thread(conversationId: "c-1"))

    #expect(thread.organisation == nil)
    #expect(thread.whistleDid == Self.own)
  }

  @Test("should name a mailbox chat's thread by the mailbox, not by the chat's own participant")
  func mailboxOfThisDevice() async throws {
    try await insert(
      type: .direct,
      participants: [
        participant(Self.own, "Me", isCurrentUser: true),
        participant(Self.organisation, "Sara", isCurrentUser: false),
      ])
    let mailboxes = MailboxStore(database: storage.database)
    // A linked device's mailbox of a chat is a DID of its own under the chat's
    try await mailboxes.insert(
      MailboxRecord(
        did: "did:peer:2.EzThisDevice", conversation: "c-1",
        wakeKey: Data(repeating: 1, count: 32), state: .active))
    let store = storage.conversations

    let thread = try await WhistleThreadsImpl(
      conversationStore: { store }, mailboxStore: { mailboxes }
    ).thread(conversationId: "c-1")

    #expect(
      thread
        == WhistleThread(
          whistleDid: "did:peer:2.EzThisDevice", organisation: Self.organisation, isOpen: true,
          isMailbox: true))
  }

  @Test("should have no thread without an own participant")
  func noOwnParticipant() async throws {
    try await insert(participants: [participant(Self.organisation, "Org", isCurrentUser: false)])

    #expect(try await threads().thread(conversationId: "c-1") == nil)
  }
}
