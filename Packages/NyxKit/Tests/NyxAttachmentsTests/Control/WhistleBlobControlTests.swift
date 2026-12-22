import Foundation
import NyxDomain
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// `WhistleBlobControl` (`docs/protocols/attachments.md`): the `blob-*` requests of a whistle
/// account go to the account's own link with the organisation as `target`; the answers are read as
/// the main account's are (`BlobGrantCodec`); the two-connection rule is the account's. The port of
/// nyx-android's `WhistleBlobControlTest`.
@Suite(.timeLimit(.minutes(1)))
struct WhistleBlobControlTests {
  static let whistleDid = "did:peer:2.EzWhistleOwnAccount"
  static let openerDid = "did:peer:2.EzOpener"
  static let threadDid = "did:peer:2.EzThread"
  static let blob = "0m2JeFP9JgrI1NtrYYWwSg"
  static let handle = "Zq3k_9LmNoPqRsTuVwXy12"
  static let token = "ls4mZPN6trddg7k7TcC_39Rly5d0VH5zWJ1BNJo8lEo"
  static let ctSize: Int64 = 483_528
  static let relay: [BlobTransport] = [.relay]

  static let typeUpload = "https://didcomm.org/navia/1.0/blob-upload"
  static let typeDownload = "https://didcomm.org/navia/1.0/blob-download"
  static let typeDelete = "https://didcomm.org/navia/1.0/blob-delete"
  static let typeUploadGrant = "https://didcomm.org/navia/1.0/blob-upload-grant"
  static let typeDownloadGrant = "https://didcomm.org/navia/1.0/blob-download-grant"
  static let typeDeleted = "https://didcomm.org/navia/1.0/blob-deleted"

  let control = FakeWhistleControl()
  let judge = BlobFeatureJudge()
  let thread = Thread()

  /// What the whistle's thread says now: its organisation target and whether it is open.
  final class Thread: Sendable {
    private let state = OSAllocatedUnfairLock(
      initialState: (target: String?.some(WhistleBlobControlTests.openerDid), open: true))

    var target: String? {
      get { state.withLock { $0.target } }
      set { state.withLock { $0.target = newValue } }
    }

    var open: Bool {
      get { state.withLock { $0.open } }
      set { state.withLock { $0.open = newValue } }
    }
  }

  func blobControl() -> WhistleBlobControl {
    let thread = thread
    return WhistleBlobControl(
      whistleDid: Self.whistleDid, isOpen: { thread.open }, target: { thread.target },
      control: control, featureJudge: judge, timeout: .seconds(1))
  }

  static var uploadGrant: String {
    #"{"blob":"\#(blob)","transport":"relay","url":"/blob/v1/\#(handle)","token":"\#(token)","valid_for":86400,"retention_days":30}"#
  }

  static var downloadGrant: String {
    #"{"blob":"\#(blob)","transport":"relay","url":"/blob/v1/\#(handle)","token":"\#(token)","ct_size":\#(ctSize),"valid_for":1800,"expires_in":86400}"#
  }

  static func replied(_ type: String, _ body: String, connection: Int = 1) -> ControlReply {
    ControlReply(result: .replied(type: type, body: body), connectionId: connection)
  }

  static func notSent(_ reason: ControlResult.Reason, connection: Int) -> ControlReply {
    ControlReply(result: .notSent(reason), connectionId: connection)
  }

  func failure<Value>(_ result: BlobControlResult<Value>) throws -> BlobControlFailure {
    try #require(result.failure)
  }

  // MARK: What is asked, and where

  @Test("an upload grant is asked on the account's own link, for blob/1, with the organisation")
  func uploadOnTheOwnLink() async throws {
    control.answer(Self.replied(Self.typeUpload + "-grant", Self.uploadGrant))

    let result = try await blobControl().requestUpload(
      ciphertextSize: Self.ctSize, transports: Self.relay)

    let asked = try #require(control.asked.first)
    #expect(control.asked.count == 1)
    #expect(asked.whistleDid == Self.whistleDid)
    #expect(asked.type == Self.typeUpload)
    #expect(asked.requires == [.blob])
    #expect(asked.members.optString("target") == Self.openerDid)
    #expect(asked.members.optLong("ct_size") == Self.ctSize)
    #expect(asked.members.optJSONArray("transports")?.optString(0) == "relay")
    let grant = try #require(result.value)
    #expect(grant.blobId == Self.blob)
    guard case .relay(let handle, let token) = grant.target else {
      Issue.record("expected a relay target")
      return
    }
    #expect(handle == Self.handle)
    #expect(token == Self.token)
  }

  @Test("the thread DID is named once the thread has one, read at each request")
  func targetIsReadEachTime() async throws {
    control.answer(Self.replied(Self.typeDownloadGrant, Self.downloadGrant))
    control.answer(Self.replied(Self.typeDownloadGrant, Self.downloadGrant))
    let blobControl = blobControl()

    _ = try await blobControl.requestDownload(
      blobId: Self.blob, ciphertextSize: Self.ctSize, transports: Self.relay)
    thread.target = Self.threadDid
    _ = try await blobControl.requestDownload(
      blobId: Self.blob, ciphertextSize: Self.ctSize, transports: Self.relay)

    #expect(
      control.asked.map { $0.members.optString("target") } == [Self.openerDid, Self.threadDid])
    #expect(control.asked[0].members.optString("blob") == Self.blob)
  }

  @Test("an upload or a download of a thread with no organisation sends nothing")
  func noOrganisation() async throws {
    thread.target = nil

    let upload = try await blobControl().requestUpload(
      ciphertextSize: Self.ctSize, transports: Self.relay)
    let download = try await blobControl().requestDownload(
      blobId: Self.blob, ciphertextSize: Self.ctSize, transports: Self.relay)

    #expect(try failure(upload) == .invalidRequest)
    #expect(try failure(download) == .invalidRequest)
    #expect(control.asked.isEmpty)
  }

  @Test("a whistle that is closed asks nothing of the link, whatever the request")
  func closedAsksNothing() async throws {
    thread.open = false
    let blobControl = blobControl()

    let upload = try await blobControl.requestUpload(
      ciphertextSize: Self.ctSize, transports: Self.relay)
    let download = try await blobControl.requestDownload(
      blobId: Self.blob, ciphertextSize: Self.ctSize, transports: Self.relay)
    let delete = try await blobControl.delete(blobId: Self.blob)

    // No call reached the link, which would have made it anew and dialled as the closed account
    #expect(try failure(upload) == .invalidRequest)
    #expect(try failure(download) == .invalidRequest)
    #expect(try failure(delete) == .invalidRequest)
    #expect(control.asked.isEmpty)
  }

  @Test("whether the whistle is open is read at each request, so one closed meanwhile is refused")
  func openIsReadEachTime() async throws {
    control.answer(Self.replied(Self.typeDeleted, #"{"blob":"\#(Self.blob)"}"#))
    let blobControl = blobControl()

    let first = try await blobControl.delete(blobId: Self.blob)
    thread.open = false
    let second = try await blobControl.delete(blobId: Self.blob)

    #expect(first.value != nil)
    #expect(try failure(second) == .invalidRequest)
    #expect(control.asked.count == 1)
  }

  @Test("a delete goes on the link with no target")
  func deleteHasNoTarget() async throws {
    control.answer(Self.replied(Self.typeDeleted, #"{"blob":"\#(Self.blob)"}"#))

    let result = try await blobControl().delete(blobId: Self.blob)

    #expect(result.value != nil)
    let asked = try #require(control.asked.first)
    #expect(asked.type == Self.typeDelete)
    #expect(asked.members.optString("blob") == Self.blob)
    #expect(!asked.members.has("target"))
  }

  @Test("a request that breaks the shape is refused before it reaches the link")
  func shapeIsCheckedFirst() async throws {
    let tooSmall = try await blobControl().requestUpload(ciphertextSize: 10, transports: Self.relay)
    let badBlob = try await blobControl().delete(blobId: "not-a-blob")

    #expect(try failure(tooSmall) == .invalidRequest)
    #expect(try failure(badBlob) == .invalidRequest)
    #expect(control.asked.isEmpty)
  }

  // MARK: What comes back

  @Test("a refusal is the mediator's code, with its wait")
  func refusal() async throws {
    control.answer(
      ControlReply(result: .nacked(code: .rateLimited, retryAfterSeconds: 3_600), connectionId: 1))

    let result = try await blobControl().requestUpload(
      ciphertextSize: Self.ctSize, transports: Self.relay)

    #expect(try failure(result) == .refused(code: .rateLimited, retryAfterSeconds: 3_600))
  }

  @Test("not_callable reads as unavailable, as on the main account")
  func notCallable() async throws {
    control.answer(
      ControlReply(result: .nacked(code: .notCallable, retryAfterSeconds: nil), connectionId: 1))

    let result = try await blobControl().delete(blobId: Self.blob)

    #expect(try failure(result) == .refused(code: .unavailable, retryAfterSeconds: nil))
  }

  @Test("a reply of another type is a bad reply")
  func wrongType() async throws {
    control.answer(Self.replied(Self.typeDownloadGrant, Self.uploadGrant))

    let result = try await blobControl().requestUpload(
      ciphertextSize: Self.ctSize, transports: Self.relay)

    #expect(try failure(result) == .badReply(.type))
  }

  @Test("a reply that breaks a member is a bad reply naming it")
  func brokenMember() async throws {
    let noToken = Self.uploadGrant.replacingOccurrences(of: Self.token, with: "short")
    control.answer(Self.replied(Self.typeUploadGrant, noToken))

    let result = try await blobControl().requestUpload(
      ciphertextSize: Self.ctSize, transports: Self.relay)

    #expect(try failure(result) == .badReply(.token))
  }

  @Test(
    "an unanswered request tells a wait that ran out from a connection lost under it",
    arguments: [(ControlResult.timedOut, false), (ControlResult.connectionLost, true)])
  func unanswered(result: ControlResult, lost: Bool) async throws {
    control.answer(ControlReply(result: result, connectionId: 1))

    let outcome = try await blobControl().delete(blobId: Self.blob)

    #expect(try failure(outcome) == .unanswered(connectionLost: lost))
  }

  @Test("why a request was not sent is passed on")
  func notSent() async throws {
    control.answer(Self.notSent(.notConnected, connection: 0))

    let result = try await blobControl().delete(blobId: Self.blob)

    #expect(try failure(result) == .notSent(.notConnected))
  }

  // MARK: The two-connection rule

  @Test("a plain ACK of a blob request is a mediator that does not serve the type")
  func ackIsMissing() async throws {
    control.answer(ControlReply(result: .acked, connectionId: 1))
    control.answer(ControlReply(result: .acked, connectionId: 2))
    let blobControl = blobControl()

    let first = try await blobControl.delete(blobId: Self.blob)
    let second = try await blobControl.delete(blobId: Self.blob)

    #expect(try failure(first) == .featureMissing(permanent: false))
    #expect(try failure(second) == .featureMissing(permanent: true))
  }

  @Test("only two connections in a row that lack blob/1 fail it for good")
  func twoConnectionsInARow() async throws {
    control.answer(Self.notSent(.featureNotListed, connection: 1))
    control.answer(Self.notSent(.noSession, connection: 1))
    control.answer(Self.notSent(.featureNotListed, connection: 2))
    let blobControl = blobControl()

    // The same connection twice is still one connection
    #expect(
      try failure(await blobControl.delete(blobId: Self.blob)) == .featureMissing(permanent: false))
    #expect(
      try failure(await blobControl.delete(blobId: Self.blob)) == .featureMissing(permanent: false))
    #expect(
      try failure(await blobControl.delete(blobId: Self.blob)) == .featureMissing(permanent: true))
  }

  @Test("a connection that serves a request breaks the run of lacking ones")
  func servedBreaksTheRun() async throws {
    control.answer(Self.notSent(.featureNotListed, connection: 1))
    control.answer(Self.replied(Self.typeDeleted, #"{"blob":"\#(Self.blob)"}"#, connection: 2))
    control.answer(Self.notSent(.featureNotListed, connection: 3))
    let blobControl = blobControl()

    _ = try await blobControl.delete(blobId: Self.blob)
    _ = try await blobControl.delete(blobId: Self.blob)

    #expect(
      try failure(await blobControl.delete(blobId: Self.blob)) == .featureMissing(permanent: false))
  }

  @Test("a request that never reached a socket, connection 0, counts for no connection")
  func connectionZero() async throws {
    for _ in 0..<3 { control.answer(Self.notSent(.featureNotListed, connection: 0)) }
    let blobControl = blobControl()

    for _ in 0..<3 {
      #expect(
        try failure(await blobControl.delete(blobId: Self.blob))
          == .featureMissing(permanent: false))
    }
  }

  // MARK: Logs

  @Test("no blob id, handle, token or target reaches a log line")
  func nothingSecretLogged() async throws {
    let sink = RecordingLogSink()
    let thread = thread
    let blobControl = WhistleBlobControl(
      whistleDid: Self.whistleDid, isOpen: { thread.open }, target: { thread.target },
      control: control, featureJudge: judge, timeout: .seconds(1),
      log: sink.log(.attachments))
    control.answer(Self.replied(Self.typeUploadGrant, Self.uploadGrant))
    control.answer(Self.replied(Self.typeDownloadGrant, #"{"blob":1}"#))

    _ = try await blobControl.requestUpload(ciphertextSize: Self.ctSize, transports: Self.relay)
    _ = try await blobControl.requestDownload(
      blobId: Self.blob, ciphertextSize: Self.ctSize, transports: Self.relay)

    for line in sink.messages {
      for secret in [Self.blob, Self.handle, Self.token, Self.openerDid, Self.whistleDid] {
        #expect(!line.contains(secret), "\(line)")
      }
    }
  }
}
