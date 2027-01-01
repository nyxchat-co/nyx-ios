import Foundation
import NyxDomain
import NyxFoundation
import NyxLogicTestSupport
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// A mailbox that serves a group: what its link coming up flushes, who the blob grants name, and
/// how a mailbox alone keeps the invite flow open.
@Suite(.timeLimit(.minutes(1)))
struct MailboxGroupsTests {
  static let ourDid = "did:peer:2.EzOurGroupMailbox"
  static let alice = "did:key:zAlice"
  static let bob = "did:key:zBob"
  static let groupId = "group-1"

  let storage: TestDatabase
  let messages = FakeMessageRepository()

  init() async throws {
    storage = try TestDatabase()
    try await storage.insert(
      conversationRecord(
        id: Self.groupId, type: .group, name: "Crew",
        participants: [participant(Self.ourDid, "Me", isCurrentUser: true)]))
    for member in [Self.alice, Self.bob] {
      try await storage.groupMembers.insertMember(
        GroupMemberRecord(
          groupId: Self.groupId, groupDid: member, displayName: member, addedAt: 1_000,
          addedByDid: Self.ourDid))
    }
    let mailboxes = MailboxStore(database: storage.database)
    try await mailboxes.insert(
      MailboxRecord(did: Self.ourDid, wakeKey: Data(repeating: 7, count: 32)))
    try await mailboxes.bind(did: Self.ourDid, conversation: Self.groupId)
  }

  @Test("a group mailbox's link coming up flushes what the group queued for each member")
  func linkUpFlushesTheGroup() async throws {
    let messages = messages
    let repository = MailboxRepositoryImpl(
      store: MailboxStore(database: storage.database), conversationStore: storage.conversations,
      groupMemberStore: storage.groupMembers, devices: storage.devices, messages: { messages })

    try await repository.onLinkUp(mailboxDid: Self.ourDid)

    let flushed = messages.calls.compactMap { call -> String? in
      if case .flushAwaitingSession(let own, let peer) = call { "\(own)>\(peer)" } else { nil }
    }
    #expect(Set(flushed) == ["\(Self.ourDid)>\(Self.alice)", "\(Self.ourDid)>\(Self.bob)"])
  }

  @Test(
    "with the mode on prekey/1 counts as listed without the main socket, and off it follows the main one"
  )
  func inviteKeysListedWithTheMode() {
    for (on, main, expected) in [(true, false, true), (false, false, false), (false, true, true)] {
      let keys = RoutedInviteKeys(
        main: FixedListing(isListed: main), channel: UnusedControl(), isMailbox: { _ in true },
        anonymityOn: { on })

      #expect(keys.listed() == expected)
    }
  }

  @Test(
    "the demand of the main socket changes when a chat is deleted, a mailbox closed or a rotation ends"
  )
  func socketDemandMoves() async throws {
    let mailboxes = MailboxStore(database: storage.database)
    var values: [[Int]] = []
    var stream = mailboxes.observeSocketDemand().makeAsyncIterator()
    values.append(try #require(try await stream.next()))

    try await mailboxes.close(did: Self.ourDid)
    values.append(try #require(try await stream.next()))
    try await storage.conversations.deleteConversationById(Self.groupId)
    values.append(try #require(try await stream.next()))

    #expect(values[0] != values[1])
    #expect(values[1] != values[2])
  }
}

private struct FixedListing: InviteKeyDirectory {
  let isListed: Bool

  func listed() -> Bool { isListed }
  func publish(did: String, kem: Data) async throws -> KeyResult<Void> { .failed(permanent: true) }
  func fetch(did: String) async throws -> KeyResult<Data> { .failed(permanent: true) }
}

private struct UnusedControl: WhistleControl {
  func request(
    whistleDid: String, type: String, requires: Set<MediatorFeature>, members: JSONObject,
    id: String?, timeout: Duration
  ) async throws -> ControlReply {
    ControlReply(result: .notSent(.notConnected), connectionId: 0)
  }

  func authentications() -> AsyncStream<String> { AsyncStream { $0.finish() } }
}
