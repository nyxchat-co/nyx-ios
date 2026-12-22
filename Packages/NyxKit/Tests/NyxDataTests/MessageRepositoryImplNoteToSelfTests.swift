import GRDB
import NyxDomain
import NyxTestSupport
import Testing

@testable import NyxData
@testable import NyxPersistence

/// The note to self over the real tables: nyx-android's `MessageRepositoryImplNoteToSelfTest`. One
/// per account, created on first open, its messages stored `SENT` and never packed, sent or
/// advertised.
@Suite(.timeLimit(.minutes(1)))
struct MessageRepositoryImplNoteToSelfTests {
  private let harness: MessageHarness

  init() throws {
    harness = try MessageHarness()
  }

  private var repository: MessageRepositoryImpl { harness.repository }

  private func noteIds() async throws -> [String] {
    try await harness.db.database.read { db in
      try String.fetchAll(
        db, sql: "SELECT id FROM conversations WHERE type = 'NOTE_TO_SELF' ORDER BY id")
    }
  }

  @Test("should create the note on the first open and return the same one afterwards")
  func createsOnce() async throws {
    let first = try await repository.getOrCreateNoteToSelf()
    let second = try await repository.getOrCreateNoteToSelf()

    #expect(first.type == .noteToSelf)
    #expect(first.isPinned)
    #expect(second.id == first.id)
    #expect(try await noteIds() == [first.id])
  }

  @Test("should make one note when two first opens race")
  func racingOpensMakeOne() async throws {
    let repository = repository
    async let one = repository.getOrCreateNoteToSelf()
    async let two = repository.getOrCreateNoteToSelf()
    let ids = try await [one.id, two.id]

    #expect(ids[0] == ids[1])
    #expect(try await noteIds().count == 1)
  }

  @Test("should store a note message sent and send, pack and advertise nothing")
  func keepsMessages() async throws {
    let note = try await repository.getOrCreateNoteToSelf()
    let draft = message(
      "n1", in: note.id, from: Conversation.noteToSelfUserId, content: "remember",
      at: 1_700_000_009_000)

    let kept = try await repository.sendMessage(draft)

    #expect(kept.status == .sent)
    #expect(try await harness.db.status(of: "n1") == MessageStatus.sent.rawValue)
    #expect(harness.socket.calls.isEmpty)
    #expect(harness.navia.packs.isEmpty && harness.navia.inserts.isEmpty)
    #expect(harness.advertiser.advertisedLater.isEmpty)
    #expect(
      try await harness.db.conversations.getConversationById(note.id)?.timestamp
        == 1_700_000_009_000)
  }

  @Test("should tell the sync recorder of a note and no peer")
  func tellsTheRecorder() async throws {
    let recorder = RecordingSync()
    repository.setSyncRecorder(recorder)
    let note = try await repository.getOrCreateNoteToSelf()

    _ = try await repository.sendMessage(
      message("n2", in: note.id, from: Conversation.noteToSelfUserId, content: "milk"))

    #expect(recorder.calls == ["sent \(note.id) message"])
    #expect(harness.socket.calls.isEmpty && harness.navia.packs.isEmpty)
  }

  @Test("should settle a note message left sending on the resend path, and send nothing")
  func settlesAStuckRow() async throws {
    let note = try await repository.getOrCreateNoteToSelf()
    try await harness.db.store(
      message("stuck", in: note.id, from: Conversation.noteToSelfUserId, status: .failed))

    _ = try await repository.resendMessage(messageId: "stuck")

    #expect(try await harness.db.status(of: "stuck") == MessageStatus.sent.rawValue)
    #expect(harness.socket.calls.isEmpty)
    #expect(harness.navia.packs.isEmpty)
  }

  @Test("should delete the note without a closing advertisement")
  func deleteAdvertisesNothing() async throws {
    let note = try await repository.getOrCreateNoteToSelf()

    try await repository.deleteConversation(note.id)

    #expect(try await noteIds().isEmpty)
    #expect(harness.advertiser.advertisedLater.isEmpty)
  }

  @Test("should find a hidden note again, so an account has one note hidden or not")
  func hiddenNoteIsFoundAgain() async throws {
    let note = try await repository.getOrCreateNoteToSelf()

    try await repository.setConversationsHidden(conversationIds: [note.id], hidden: true)
    let found = try await repository.getOrCreateNoteToSelf()

    #expect(found.id == note.id)
    #expect(found.isHidden)
    #expect(try await noteIds() == [note.id])

    try await repository.setConversationsHidden(conversationIds: [note.id], hidden: false)
    let revealed = try await repository.getOrCreateNoteToSelf()

    #expect(revealed.id == note.id)
    #expect(!revealed.isHidden)
    #expect(try await noteIds() == [note.id])
  }
}
