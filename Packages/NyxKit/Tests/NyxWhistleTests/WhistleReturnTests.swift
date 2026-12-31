import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments
@testable import NyxWhistle

/// What a departure cuts off is not dialled for at the return, so that no account connects in the
/// same moment as the main one: each comes back at its own ordinary time.
@Suite(.timeLimit(.minutes(1)))
struct WhistleReturnTests {
  private static let did = WhistleLinksTests.did
  private static let organisation = "did:peer:2.peer"

  /// Takes the app away and back, once the links have closed `socket` and `whileAway` has ended.
  private func leaveAndReturn(
    _ rig: WhistleLinksTests, _ socket: ScriptedSocket, whileAway: () async -> Void = {}
  ) async {
    rig.visibility.background()
    #expect(await waitUntil { socket.isEnded })
    #expect(await waitUntil { rig.tor.calls.last == "dormant:true" })
    await whileAway()
    rig.visibility.foreground()
    // The return has resumed the links and drawn the moment of each poll
    try? await Task.sleep(for: .milliseconds(100))
  }

  /// Nothing is dialled before the link's own poll, 25 s on with this draw, and it is then.
  private func expectOwnTime(_ rig: WhistleLinksTests) async {
    #expect(rig.sockets.opened.count == 1)
    rig.clock.advance(by: .seconds(4))
    try? await Task.sleep(for: .milliseconds(100))
    #expect(rig.sockets.opened.count == 1)
    #expect(
      await waitUntil {
        rig.clock.advance(by: .seconds(5))
        return rig.sockets.opened.count == 2
      })
  }

  @Test("a delete cut off by the departure brings its account back at the link's own time")
  func deleteInFlight() async throws {
    let rig = WhistleLinksTests()
    let socket = try await rig.bringUp(Self.did, features: ["blob/1"])
    let links = rig.links
    let (stops, stop) = AsyncStream<Void>.makeStream()
    let visibility = rig.visibility
    let deletes = WhistleBlobDeletes(
      session: FakeSessionUsable(), store: { OneDelete() },
      lanes: {
        DeleteLane(
          grants: WhistleBlobControl(
            whistleDid: Self.did, isOpen: { true }, target: { Self.organisation }, control: links,
            featureJudge: BlobFeatureJudge()))
      },
      connections: { AsyncStream { $0.finish() } },
      thread: { _ in
        WhistleThread(
          whistleDid: Self.did, organisation: "did:org", isOpen: true, isMailbox: false)
      },
      isUp: { links.isUp($0) },
      awaitUp: { await links.awaitUpForTurn($0, timeout: .seconds(60)) },
      giveUp: { links.giveUp($0) }, maximum: { false },
      turns: ChatTurns(clock: TestClock(), randomUnit: { 0.5 }),
      visible: { visibility.isVisible() }, stops: { stops },
      log: RecordingLogSink().log(.attachments))
    deletes.wake()
    #expect(await waitUntil { socket.sent.count == 2 })

    await leaveAndReturn(rig, socket) { stop.yield() }

    await expectOwnTime(rig)
  }

  @Test("a request cut off by the departure does not dial at the return")
  func requestInFlight() async throws {
    let rig = WhistleLinksTests()
    let socket = try await rig.bringUp(Self.did, features: ["blob/1"])
    let asking = Task {
      try await rig.links.request(
        whistleDid: Self.did, type: MediatorPlaintext.typeCallAuth, requires: [],
        members: JSONObject(), id: nil, timeout: .seconds(600))
    }
    #expect(await waitUntil { socket.sent.count == 2 })

    await leaveAndReturn(rig, socket)

    #expect(try await asking.value.result == .connectionLost)
    await expectOwnTime(rig)
  }

  @Test("a send cut off by the departure does not dial at the return")
  func sendInFlight() async throws {
    let rig = WhistleLinksTests()
    let socket = try await rig.bringUp(Self.did)
    let sending = Task {
      try await rig.links.send(
        whistleDid: Self.did, to: Self.organisation, envelope: #"{"id":"m-1"}"#, openNavia: false)
    }
    #expect(await waitUntil { socket.sent.count == 2 })

    await leaveAndReturn(rig, socket)

    #expect(try await sending.value != .acked)
    await expectOwnTime(rig)
  }

  @Test("a mailbox send cut off by the departure does not dial at the return")
  func mailboxSendInFlight() async throws {
    let rig = MailboxLinksTests()
    rig.links.onSessionOpen()
    rig.links.wake(MailboxLinksTests.did)
    try await rig.acknowledgeAuth()
    let socket = rig.sockets.sockets[0]
    #expect(await waitUntil { rig.links.isUp(MailboxLinksTests.did) })
    let sending = Task {
      try await rig.links.send(
        mailboxDid: MailboxLinksTests.did, to: Self.organisation, envelope: #"{"id":"m-1"}"#,
        openNavia: false)
    }
    #expect(await waitUntil { socket.sent.count == 2 })

    rig.visibility.background()
    #expect(
      await waitUntil {
        rig.clock.advance(by: .seconds(1))
        return socket.isEnded
      })
    #expect(try await sending.value != .acked)
    rig.visibility.foreground()
    try await Task.sleep(for: .milliseconds(100))
    rig.clock.advance(by: .seconds(10))
    try await Task.sleep(for: .milliseconds(100))

    #expect(rig.sockets.opened.count == 1)
  }

  @Test("a turn that comes right after the return dials at once, not after the link's moment")
  func turnRightAfterTheReturn() async throws {
    let rig = MailboxLinksTests()
    rig.links.onSessionOpen()
    rig.links.wake(MailboxLinksTests.did)
    try await rig.acknowledgeAuth()
    let socket = rig.sockets.sockets[0]
    #expect(await waitUntil { rig.links.isUp(MailboxLinksTests.did) })
    rig.visibility.background()
    #expect(
      await waitUntil {
        rig.clock.advance(by: .seconds(1))
        return socket.isEnded
      })
    rig.visibility.foreground()

    let turn = Task {
      await rig.links.awaitUpForTurn(MailboxLinksTests.did, timeout: .seconds(600))
    }

    #expect(await waitUntil { rig.sockets.opened.count == 2 })
    turn.cancel()
  }
}

/// One whistle chat with one blob to delete, which no answer ever settles.
private struct OneDelete: BlobDeleteQueue {
  func pendingBlobDeletes() async throws -> [AttachmentRecord] {
    [
      AttachmentRecord(
        id: "a", messageId: "sent-1", conversationId: WhistleLinksTests.conversation,
        messageTimestamp: 1_000, itemIndex: 0, kind: "FILE", mediaType: "application/pdf",
        filename: "report.pdf", size: 0, paddedSize: 0, blobId: "AAAAAAAAAAAAAAAAAAAAAA",
        blobKey: Data(count: 32), digest: Data(count: 32), localFile: "a.nyxb",
        transferState: TransferState.uploaded.rawValue)
    ]
  }

  func blobDeleteDone(itemId: String) async throws -> Bool { false }
}

/// The lane of that chat: the real blob control over the real link, and no bytes.
private struct DeleteLane: WhistleBlobLanes {
  let grants: any BlobGrants

  func laneOf(conversationId: String) async throws -> BlobLane? {
    BlobLane(grants: grants, uploads: NoBytes(), downloads: NoBytes())
  }
}

private struct NoBytes: BlobUploads, BlobDownloads {
  struct Unused: Error {}

  func put(target: BlobTarget, ciphertextSize: Int64, file: URL, offset: Int64, length: Int64)
    async throws -> BlobPutResult
  { throw Unused() }

  func queryUpload(target: BlobTarget, ciphertextSize: Int64) async throws -> BlobPutResult {
    throw Unused()
  }

  func get(
    target: BlobTarget, blobId: String, ciphertextSize: Int64, offset: Int64,
    sink: any BlobByteSink
  ) async throws -> BlobGetResult { throw Unused() }
}
