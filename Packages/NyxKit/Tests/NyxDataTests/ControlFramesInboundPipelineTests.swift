import NyxFixtures
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData
@testable import NyxDomain
@testable import NyxNetwork
@testable import NyxPersistence

/// Each control frame of `control_frames_fixture.json` through the real inbound path:
/// `WebSocketManager`, `WebSocketInitializer`, the journal of the fixture's database and
/// `IncomingControlFrameHandler` (`InboundPipelineFixture`). A frame is a known type: it is
/// journaled, handled, settled `DONE` and ACKed by its delivery id. None is dropped unjournaled and
/// none is left `PENDING`.
@Suite(.timeLimit(.minutes(2)))
struct ControlFramesInboundPipelineTests {
  static let ourDID = "did:peer:2.EzOurPairwiseDid"
  static let peerDID = "did:peer:2.EzPeerPairwiseDid"
  static let conversationID = "direct-1"

  private func rows(_ database: TestDatabase) async throws -> [InboxJournalRecord] {
    try await database.database.read { db in try InboxJournalRecord.fetchAll(db) }
  }

  @Test("journals, handles, settles and ACKs a frame of each control type")
  func routesEachType() async throws {
    // Given
    let pipeline = try InboundPipelineFixture()
    let conversation = Self.directConversation()
    pipeline.fakes.messages.stub {
      $0.findConversationByParticipantDid = { did in did == Self.peerDID ? conversation : nil }
      $0.getConversationById = { id in id == Self.conversationID ? conversation : nil }
    }
    pipeline.packer.answer { _ in .packed(FakeFramePacker.packed) }
    let frames = try ControlFramesFixture.frames().filter(\.isValid)
    var firstOfType: [String: ControlFramesFixture.Frame] = [:]
    for frame in frames where firstOfType[frame.type] == nil { firstOfType[frame.type] = frame }
    #expect(Set(firstOfType.keys) == Set(Self.controlTypes.map(\.rawValue)))
    try await pipeline.start()

    // When
    var expectedAcks: [String] = []
    for (index, type) in Self.controlTypes.enumerated() {
      let frame = try #require(firstOfType[type.rawValue])
      let payload = "control-jwe-\(index)"
      pipeline.navia.stubUnpack(
        payload,
        to: InboundPipelineFixture.message(
          "control-\(index)", type: type.rawValue, body: try #require(frame.body.serialized()),
          from: Self.peerDID, to: Self.ourDID))
      try await pipeline.receive(InboundPipelineFixture.delivery("delivery-\(index)", payload))
      expectedAcks.append("\(InboundPipelineFixture.typeAck) [delivery-\(index)]")
    }

    // Then - each was looked up once by the handler, journaled DONE and ACKed by its delivery id
    let journaled = try await rows(pipeline.database)
    #expect(journaled.count == Self.controlTypes.count)
    #expect(journaled.allSatisfy { $0.state == InboxJournalState.done.rawValue })
    #expect(pipeline.packed == expectedAcks)
    let lookups = pipeline.fakes.messages.calls.filter {
      $0 == .findConversationByParticipantDid(Self.peerDID)
    }
    #expect(lookups.count == Self.controlTypes.count)
  }

  @Test("settles and ACKs a frame the handler cannot read, and journals it DONE")
  func settlesAnUnreadableFrame() async throws {
    // Given
    let pipeline = try InboundPipelineFixture()
    pipeline.packer.answer { _ in .packed(FakeFramePacker.packed) }
    try await pipeline.start()
    for (index, type) in Self.controlTypes.enumerated() {
      pipeline.navia.stubUnpack(
        "bad-jwe-\(index)",
        to: InboundPipelineFixture.message(
          "bad-\(index)", type: type.rawValue, body: #"{"unexpected":true}"#, from: Self.peerDID,
          to: Self.ourDID))
    }

    // When
    for index in Self.controlTypes.indices {
      try await pipeline.receive(
        InboundPipelineFixture.delivery("bad-\(index)", "bad-jwe-\(index)"))
    }

    // Then - nothing was looked up, nothing stays PENDING and every delivery is ACKed
    #expect(pipeline.fakes.messages.calls.isEmpty)
    let journaled = try await rows(pipeline.database)
    #expect(journaled.count == Self.controlTypes.count)
    #expect(journaled.allSatisfy { $0.state == InboxJournalState.done.rawValue })
    #expect(pipeline.packed.count == Self.controlTypes.count)
  }

  private static let controlTypes: [DIDCommType] = [
    .chatTimer, .reaction, .messageEdit, .messageDelete, .contactConfirm, .pin,
  ]

  private static func directConversation() -> Conversation {
    Conversation(
      id: conversationID, name: nil,
      participants: [
        Participant(
          userId: ourDID, displayName: "Me", avatarUrl: nil, role: .member, joinedAt: 0,
          isCurrentUser: true),
        Participant(
          userId: peerDID, displayName: "Ana", avatarUrl: nil, role: .member, joinedAt: 0,
          isCurrentUser: false),
      ],
      lastMessage: nil, unreadCount: 0, isPinned: false, createdAt: 0,
      updatedAt: 0, type: .direct, status: .active, avatarUrl: nil)
  }
}
