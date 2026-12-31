import NyxFoundation
import NyxLogicTestSupport
import NyxProtocol
import Testing

@testable import NyxDomain

/// `PrepareScanVerificationUseCase` and `MarkInviteExportedUseCase`: nyx-android's
/// `ScanVerificationUseCasesTest`, what the scanner records and sends before its INVITE, and the
/// mark an invite code gets before it leaves the screen.
struct ScanVerificationUseCasesTests {
  private let verification = FakeContactVerificationRepository()
  private let invites = FakeInviteRepository()
  private var prepare: PrepareScanVerificationUseCase {
    PrepareScanVerificationUseCase(
      verification: verification,
      log: NyxLog(.contacts, sink: RecordingLogSink(), debugLevelsEnabled: true))
  }

  @Test("a confirm in person names its chat as what the person acted in")
  func confirmNamesTheChat() async throws {
    let outbox = FakeControlOutboxRepository()
    let confirm = ConfirmInPersonUseCase(
      verification: verification, flushControlOutbox: FlushControlOutboxUseCase(repository: outbox))

    #expect(try await confirm(conversationId: "chat", codeDid: "did:key:zCode", nonce: "nonce"))

    #expect(await waitUntil { outbox.flushCount == 1 })
    #expect(outbox.calls == [.flushActedIn("chat")])
  }

  private var recognise: RecogniseCodeUseCase {
    RecogniseCodeUseCase(
      verification: verification, inviteRepository: invites,
      log: NyxLog(.contacts, sink: RecordingLogSink(), debugLevelsEnabled: true))
  }

  @Test(
    "every intake keeps how the code was read and its nonce", arguments: [ScanIntake.camera, .link])
  func everyIntakeIsRecorded(intake: ScanIntake) async throws {
    try await prepare(conversationId: "row", intake: intake, nonce: "nonce")

    #expect(
      verification.calls == [.recordScan(conversationId: "row", intake: intake, nonce: "nonce")])
  }

  @Test("a failed preparation lets the INVITE go out, and cancellation passes on")
  func failedPreparationGoesOn() async throws {
    verification.stub { $0.recordScan = { _, _, _ in throw TestFailure("db closed") } }
    try await prepare(conversationId: "row", intake: .camera, nonce: "nonce")

    verification.stub { $0.recordScan = { _, _, _ in throw CancellationError() } }
    await #expect(throws: CancellationError.self) {
      try await prepare(conversationId: "row", intake: .camera, nonce: "nonce")
    }
  }

  @Test("a set that names a chat of ours recognises the code, and sends nothing")
  func setNamesAChat() async throws {
    let set = try #require(KnownTags(bytes: [UInt8](repeating: 1, count: KnownTags.byteCount)))
    invites.stub { $0.fetchKnownTags = { _, _, _ in set } }
    verification.stub {
      $0.recognise = { _, _, _, _ in KnownChat(conversationId: "chat", contactName: "Sara") }
    }

    let chat = try await recognise(codeDid: "did:code", nonce: "n", via: "did:scan")

    #expect(chat == KnownChat(conversationId: "chat", contactName: "Sara"))
    #expect(
      invites.calls == [
        .pendingInviteDids, .fetchKnownTags(codeDid: "did:code", nonce: "n", via: "did:scan"),
      ])
    #expect(
      verification.calls == [
        .recognise(codeDid: "did:code", nonce: "n", excluding: nil, includingBlocked: true)
      ])
  }

  @Test(
    "a code this device made itself is never read back: its set holds the tags of our own chats")
  func ownCodeIsNotRecognised() async throws {
    let set = try #require(KnownTags(bytes: [UInt8](repeating: 1, count: KnownTags.byteCount)))
    invites.stub {
      $0.pendingInviteDids = { ["did:code"] }
      $0.fetchKnownTags = { _, _, _ in set }
    }
    verification.stub {
      $0.recognise = { _, _, _, _ in KnownChat(conversationId: "chat", contactName: "Sara") }
    }

    #expect(try await recognise(codeDid: "did:code", nonce: "n", via: "did:scan") == nil)
    #expect(verification.calls.isEmpty)
  }

  @Test("a set that cannot be read, or names no chat of ours, recognises nothing")
  func noRecognition() async throws {
    #expect(try await recognise(codeDid: "did:code", nonce: "n", via: "did:scan") == nil)
    #expect(verification.calls.isEmpty)

    let set = try #require(KnownTags(bytes: [UInt8](repeating: 1, count: KnownTags.byteCount)))
    invites.stub { $0.fetchKnownTags = { _, _, _ in set } }
    #expect(try await recognise(codeDid: "did:code", nonce: "n", via: "did:scan") == nil)
  }

  @Test("the nonce of the payload is marked, and the code goes on a yes")
  func payloadNonceIsMarked() async {
    let marked = await MarkInviteExportedUseCase(inviteRepository: invites)(
      #"{"did":"did:peer:2.Ez","nonce":"n-1","name":"Sara"}"#)

    #expect(marked)
    #expect(invites.calls == [.markExported(nonce: "n-1")])
  }

  @Test(
    "a payload with no nonce, a blank one or no JSON is refused without a mark",
    arguments: [#"{"did":"x"}"#, #"{"nonce":" "}"#, "{}", "not json"])
  func unmarkablePayloadIsRefused(payload: String) async {
    let marked = await MarkInviteExportedUseCase(inviteRepository: invites)(payload)

    #expect(!marked)
    #expect(invites.calls.isEmpty)
  }
}
