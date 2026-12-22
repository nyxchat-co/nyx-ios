import Foundation
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments
@testable import NyxNetwork

/// `BlobControl` (`docs/protocols/attachments.md`, "Mediator control frames and transport"): the
/// three request bodies as the protocol writes them, sent only on a connection whose session lists
/// `blob/1` and under a fresh id per attempt; the strict reading of the three replies; every NACK
/// code and every `ControlResult` mapped to a `BlobControlFailure`; the two-connection rule; and
/// nothing of a grant in a log line or a string. The port of nyx-android's `BlobControlTest`, case
/// for case.
///
/// The control plane is real (`MediatorControlClient` over a `ControlCorrelator`); Navia's pack
/// and the socket write are the fakes of `MediatorControlClientTests`, and the 10 s wait runs on a
/// `TestClock`. Where Android runs the background follower with `runCurrent()`, a test waits until
/// the connection is judged (`BlobControl.judgedConnectionID`).
@Suite(.timeLimit(.minutes(1)))
struct BlobControlTests {
  static let socketDID = "did:peer:2.EzSocketDid"
  static let mediatorDID = "did:peer:2.EzMediatorDid"
  static let nonce = "nxOV5L-Q5IU1RQVVwZqaVg"
  static let packed = FakeFramePacker.packed
  static let mediator = "https://mediator.nyxchat.co"

  static let typeUpload = "https://didcomm.org/navia/1.0/blob-upload"
  static let typeDownload = "https://didcomm.org/navia/1.0/blob-download"
  static let typeDelete = "https://didcomm.org/navia/1.0/blob-delete"
  static let typeUploadGrant = "https://didcomm.org/navia/1.0/blob-upload-grant"
  static let typeDownloadGrant = "https://didcomm.org/navia/1.0/blob-download-grant"
  static let typeDeleted = "https://didcomm.org/navia/1.0/blob-deleted"

  static let blob = "0m2JeFP9JgrI1NtrYYWwSg"
  static let otherBlob = "iy7Z1u_E9jHEhjwiMU7tpg"
  static let handle = "Zq3k_9LmNoPqRsTuVwXy12"
  static let token = "ls4mZPN6trddg7k7TcC_39Rly5d0VH5zWJ1BNJo8lEo"
  static let ctSize: Int64 = 483_528

  static let both: [BlobTransport] = [.relay]

  static let rawOpen = "<raw:"
  static let rawClose = ":raw>"

  let packer = FakeFramePacker()
  let writer = FakeConnectionWriter()
  let dids = FakeMediatorDidRepository()
  let lock = FakeLockDeadlineCheck()
  let correlator = ControlCorrelator()
  let clock = TestClock()
  let sink = RecordingLogSink()
  let client: MediatorControlClient
  private let connectionIDs = OSAllocatedUnfairLock(initialState: 0)

  init() {
    client = MediatorControlClient(
      correlator: correlator,
      writer: { [writer] in writer },
      packer: packer,
      mediatorDidRepository: dids,
      lockDeadlineCheck: lock,
      mediatorDID: Self.mediatorDID,
      clock: clock,
      newID: WireLimits.newID,
      log: sink.log(.websocket)
    )
  }

  var connectionID: Int { connectionIDs.withLock { $0 } }

  func blobControl() -> BlobControl {
    BlobControl(
      controlClient: client,
      log: sink.log(.attachments))
  }

  /// A new authenticated connection whose session lists `features`, or that has no session; the
  /// pack and the write succeed. Returns once `control` has judged it.
  func connect(_ control: BlobControl, features: Set<MediatorFeature>? = [.blob])
    async throws
  {
    let previous = connectionID
    if previous > 0 { correlator.onConnectionEnded(connectionID: previous) }
    let id = connectionIDs.withLock { id in
      id += 2
      return id
    }
    correlator.onAuthenticated(
      connectionID: id, session: features.map { MediatorSession(nonce: Self.nonce, features: $0) })
    dids.did = Self.socketDID
    packer.answer(nil)
    writer.answer(nil)
    try #require(await waitUntil { control.judgedConnectionID == id })
  }

  var lastID: String { packer.lastID }

  private func lastBody() throws -> JSONObject {
    try #require(packer.plaintexts.last?.opt("body")?.objectValue)
  }

  /// Starts `body` and runs it up to its wait for the answer.
  func started<Value: Sendable>(_ body: @escaping @Sendable () async throws -> Value)
    async throws -> Task<Value, any Error>
  {
    let waiting = clock.sleeperCount
    let task = Task { try await body() }
    try #require(await clock.waitForSleepers(waiting + 1))
    return task
  }

  /// The mediator answers the last request with a content reply of `type` whose body is `body`
  /// plus its `request_id`. A string member written as `raw(_:)` goes into the text as the number
  /// it spells, as Android's org.json writes a whole double such as `30.0` as `30`.
  func reply(_ type: String, _ body: JSONObject) throws {
    var withID = body
    withID["request_id"] = .string(lastID)
    let text = try #require(withID.serialized())
      .replacingOccurrences(of: "\"" + Self.rawOpen, with: "")
      .replacingOccurrences(of: Self.rawClose + "\"", with: "")
    correlator.onReply(connectionID: connectionID, requestID: lastID, type: type, body: text)
  }

  static func raw(_ number: String) -> JSONValue { .string(rawOpen + number + rawClose) }

  func nack(_ code: NackCode, _ retryAfter: Int64? = nil) {
    correlator.onNack(
      connectionID: connectionID, ids: [lastID], code: code, retryAfterSeconds: retryAfter)
  }

  static func uploadGrant() -> JSONObject {
    JSONObject([
      "blob": .string(blob), "transport": .string("relay"), "url": .string("/blob/v1/\(handle)"),
      "token": .string(token), "valid_for": .integer(86_400), "retention_days": .integer(30),
    ])
  }

  static func downloadGrant() -> JSONObject {
    JSONObject([
      "blob": .string(blob), "transport": .string("relay"), "url": .string("/blob/v1/\(handle)"),
      "token": .string(token), "ct_size": .integer(ctSize), "valid_for": .integer(1_800),
      "expires_in": .integer(86_400),
    ])
  }

  func failure<Value>(_ result: BlobControlResult<Value>) throws -> BlobControlFailure {
    try #require(result.failure)
  }

  private func expectNothingPackedOrWritten(sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(packer.calls.isEmpty, sourceLocation: sourceLocation)
    #expect(writer.writes.isEmpty, sourceLocation: sourceLocation)
  }

  // MARK: - The requests

  @Test(
    "should send blob-upload with the session, ct_size and transports only, from the socket DID to the mediator"
  )
  func uploadRequest() async throws {
    let control = blobControl()
    try await connect(control)

    _ = try await started {
      try await control.requestUpload(ciphertextSize: Self.ctSize, transports: Self.both)
    }

    #expect(packer.calls.count == 1)
    let message = try #require(packer.plaintexts.first)
    #expect(message.optString("type") == Self.typeUpload)
    #expect(message.optString("from") == Self.socketDID)
    #expect(message.optJSONArray("to") == JSONArray([Self.mediatorDID]))
    let uuid = try #require(UUID(uuidString: message.optString("id")))
    #expect(uuid.uuid.6 >> 4 == 4)
    let body = try lastBody()
    #expect(Set(body.keys) == ["session", "ct_size", "transports"])
    #expect(body.optString("session") == Self.nonce)
    #expect(body.opt("ct_size")?.integerValue == Self.ctSize)
    #expect(body.opt("transports")?.arrayValue?.serialized() == #"["relay"]"#)
    #expect(writer.writes == [.init(connectionID: connectionID, frame: Self.packed)])
  }

  @Test("should list only the relay for a whistle upload")
  func whistleUpload() async throws {
    let control = blobControl()
    try await connect(control)

    _ = try await started {
      try await control.requestUpload(ciphertextSize: Self.ctSize, transports: Self.both)
    }

    #expect(try lastBody().opt("transports")?.arrayValue?.serialized() == #"["relay"]"#)
  }

  @Test("should send blob-download with the session, the blob and transports only")
  func downloadRequest() async throws {
    let control = blobControl()
    try await connect(control)

    _ = try await started {
      try await control.requestDownload(
        blobId: Self.blob, ciphertextSize: Self.ctSize, transports: Self.both)
    }

    #expect(packer.plaintexts.count == 1)
    #expect(packer.plaintexts.first?.optString("type") == Self.typeDownload)
    let body = try lastBody()
    #expect(Set(body.keys) == ["session", "blob", "transports"])
    #expect(body.optString("blob") == Self.blob)
    #expect(body.opt("transports")?.arrayValue?.serialized() == #"["relay"]"#)
  }

  @Test("should send blob-delete with the session and the blob only")
  func deleteRequest() async throws {
    let control = blobControl()
    try await connect(control)

    _ = try await started { try await control.delete(blobId: Self.blob) }

    #expect(packer.plaintexts.count == 1)
    #expect(packer.plaintexts.first?.optString("type") == Self.typeDelete)
    let body = try lastBody()
    #expect(Set(body.keys) == ["session", "blob"])
    #expect(body.optString("blob") == Self.blob)
  }

  @Test("should mint a fresh id for every attempt")
  func freshID() async throws {
    let control = blobControl()
    try await connect(control)

    let firstRequest = try await started {
      try await control.requestUpload(ciphertextSize: Self.ctSize, transports: Self.both)
    }
    let first = lastID
    nack(.replayed)
    _ = try await firstRequest.value
    _ = try await started {
      try await control.requestUpload(ciphertextSize: Self.ctSize, transports: Self.both)
    }
    let second = lastID

    #expect(first != second)
    let uuid = try #require(UUID(uuidString: second))
    #expect(uuid.uuid.6 >> 4 == 4)
  }

  @Test("should send nothing for a request that breaks the control rules")
  func invalidRequests() async throws {
    let control = blobControl()
    try await connect(control)

    let failures = [
      try failure(await control.requestUpload(ciphertextSize: 87, transports: Self.both)),
      try failure(await control.requestUpload(ciphertextSize: 104_883_273, transports: Self.both)),
      try failure(await control.requestUpload(ciphertextSize: Self.ctSize, transports: [])),
      try failure(
        await control.requestUpload(ciphertextSize: Self.ctSize, transports: [.relay, .relay])),
      try failure(
        await control.requestDownload(
          blobId: "not-a-blob", ciphertextSize: Self.ctSize, transports: Self.both)),
      try failure(
        await control.requestDownload(
          blobId: "0m2JeFP9JgrI1NtrYYWwSh", ciphertextSize: Self.ctSize, transports: Self.both)),
      try failure(
        await control.requestDownload(blobId: Self.blob, ciphertextSize: 87, transports: Self.both)),
      try failure(
        await control.requestDownload(
          blobId: Self.blob, ciphertextSize: Self.ctSize, transports: [])),
      try failure(await control.delete(blobId: String(Self.blob.dropLast()))),
    ]

    #expect(failures == Array(repeating: .invalidRequest, count: 9))
    expectNothingPackedOrWritten()
  }

  @Test("should send the smallest and the largest object size")
  func objectSizeBounds() async throws {
    let control = blobControl()
    try await connect(control)

    _ = try await started {
      try await control.requestUpload(ciphertextSize: 88, transports: Self.both)
    }
    _ = try await started {
      try await control.requestUpload(ciphertextSize: 104_883_272, transports: Self.both)
    }

    #expect(
      packer.plaintexts.map { $0.opt("body")?.objectValue?.opt("ct_size")?.integerValue }
        == [88, 104_883_272])
  }

  // MARK: - The blob/1 gate

  @Test("should send nothing without a connection")
  func noConnection() async throws {
    let control = blobControl()

    #expect(
      try failure(await control.requestUpload(ciphertextSize: Self.ctSize, transports: Self.both))
        == .notSent(.notConnected))
    expectNothingPackedOrWritten()
  }

  @Test("should send nothing on a connection whose AUTH ACK carried no session, an old mediator")
  func noSession() async throws {
    let control = blobControl()
    try await connect(control, features: nil)

    #expect(
      try failure(await control.requestUpload(ciphertextSize: Self.ctSize, transports: Self.both))
        == .featureMissing(permanent: false))
    #expect(
      try failure(
        await control.requestDownload(
          blobId: Self.blob, ciphertextSize: Self.ctSize, transports: Self.both))
        == .featureMissing(permanent: false))
    #expect(
      try failure(await control.delete(blobId: Self.blob)) == .featureMissing(permanent: false))
    expectNothingPackedOrWritten()
  }

  @Test(
    "should send nothing on a session that lists no feature, as today's production does, or lists others"
  )
  func featureNotListed() async throws {
    let control = blobControl()
    try await connect(control, features: [])
    #expect(
      try failure(await control.requestUpload(ciphertextSize: Self.ctSize, transports: Self.both))
        == .featureMissing(permanent: false))

    try await connect(control, features: [.push, .call, .iceServers])
    let second = try failure(
      await control.requestDownload(
        blobId: Self.blob, ciphertextSize: Self.ctSize, transports: Self.both))
    guard case .featureMissing = second else {
      Issue.record("expected featureMissing, got \(second)")
      return
    }

    expectNothingPackedOrWritten()
  }

  // MARK: - The two-connection rule

  @Test("should fail for good only once two connections in a row lacked blob 1")
  func twoConnectionRule() async throws {
    let control = blobControl()

    try await connect(control, features: [])
    let first = try failure(
      await control.requestUpload(ciphertextSize: Self.ctSize, transports: Self.both))
    try await connect(control, features: nil)
    let second = try failure(
      await control.requestUpload(ciphertextSize: Self.ctSize, transports: Self.both))

    #expect(first == .featureMissing(permanent: false))
    #expect(first.retry == .nextConnection)
    #expect(second == .featureMissing(permanent: true))
    #expect(second.retry == .never)
  }

  @Test("should count a connection once, however often it is asked")
  func countsOnce() async throws {
    let control = blobControl()
    try await connect(control, features: [])

    var failures: [BlobControlFailure] = []
    for _ in 0..<3 {
      failures.append(
        try failure(await control.requestUpload(ciphertextSize: Self.ctSize, transports: Self.both))
      )
    }

    #expect(failures == Array(repeating: .featureMissing(permanent: false), count: 3))
  }

  @Test(
    "should start counting again after a connection that lists blob 1, even one it never sent on")
  func countingRestarts() async throws {
    let control = blobControl()

    try await connect(control, features: [])
    _ = try await control.requestUpload(ciphertextSize: Self.ctSize, transports: Self.both)
    try await connect(control, features: [.blob])
    try await connect(control, features: [])

    #expect(
      try failure(await control.requestUpload(ciphertextSize: Self.ctSize, transports: Self.both))
        == .featureMissing(permanent: false))
  }

  @Test("should count the connections it saw before the first request")
  func countsEarlierConnections() async throws {
    let control = blobControl()

    try await connect(control, features: [])
    try await connect(control, features: [])

    #expect(
      try failure(await control.delete(blobId: Self.blob)) == .featureMissing(permanent: true))
  }

  @Test(
    "should read a plain ACK as a mediator that does not serve the type, and count its connection as lacking blob 1"
  )
  func plainAck() async throws {
    let control = blobControl()

    try await connect(control)
    let first = try await started {
      try await control.requestUpload(ciphertextSize: Self.ctSize, transports: Self.both)
    }
    correlator.onAck(connectionID: connectionID, ids: [lastID])
    let firstResult = try await first.value
    try await connect(control)
    let second = try await started {
      try await control.requestDownload(
        blobId: Self.blob, ciphertextSize: Self.ctSize, transports: Self.both)
    }
    correlator.onAck(connectionID: connectionID, ids: [lastID])

    #expect(try failure(firstResult) == .featureMissing(permanent: false))
    #expect(try failure(await second.value) == .featureMissing(permanent: true))
  }

  @Test("should not count a connection that served a grant")
  func servedGrant() async throws {
    let control = blobControl()

    try await connect(control, features: [])
    try await connect(control)
    let granted = try await started {
      try await control.requestUpload(ciphertextSize: Self.ctSize, transports: Self.both)
    }
    try reply(Self.typeUploadGrant, Self.uploadGrant())
    let grantedResult = try await granted.value
    try await connect(control, features: [])

    #expect(grantedResult.value != nil)
    #expect(
      try failure(await control.requestUpload(ciphertextSize: Self.ctSize, transports: Self.both))
        == .featureMissing(permanent: false))
  }
}

extension JSONObject {
  /// This object with `name` set to `value`, or removed for nil: org.json's `put`, and `remove`.
  func with(_ name: String, _ value: JSONValue?) -> JSONObject {
    var copy = self
    copy[name] = value
    return copy
  }
}
