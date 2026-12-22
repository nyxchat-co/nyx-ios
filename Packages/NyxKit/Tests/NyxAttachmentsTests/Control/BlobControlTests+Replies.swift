import Foundation
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments
@testable import NyxNetwork

/// The tests of `BlobControlTests` on the replies; nACK codes; the other control results; logs and
/// strings.
extension BlobControlTests {
  // MARK: - The replies

  @Test("should read a relay upload grant, its handle from the relay path and its token")
  func relayUploadGrant() async throws {
    let control = blobControl()
    try await connect(control)

    let request = try await started {
      try await control.requestUpload(ciphertextSize: Self.ctSize, transports: Self.both)
    }
    try reply(Self.typeUploadGrant, Self.uploadGrant().with("unknown_member", .string("ignored")))

    let grant = try #require(try await request.value.value)
    guard case .relay(let handle, let token) = grant.target else {
      Issue.record("expected a relay target")
      return
    }
    #expect(handle == Self.handle)
    #expect(token == Self.token)
    #expect(grant.validForSeconds == 86_400)
  }

  @Test("should read a relay download grant")
  func downloadGrants() async throws {
    let control = blobControl()
    try await connect(control)

    let request = try await started {
      try await control.requestDownload(
        blobId: Self.blob, ciphertextSize: Self.ctSize, transports: Self.both)
    }
    try reply(Self.typeDownloadGrant, Self.downloadGrant())
    let grant = try #require(try await request.value.value)

    #expect(grant.blobId == Self.blob)
    guard case .relay(let handle, _) = grant.target else {
      Issue.record("expected a relay target")
      return
    }
    #expect(handle == Self.handle)
    #expect(grant.ciphertextSize == Self.ctSize)
    #expect(grant.validForSeconds == 1_800)
    #expect(grant.expiresInSeconds == 86_400)
  }

  @Test("should read blob-deleted for the blob it deleted")
  func blobDeleted() async throws {
    let control = blobControl()
    try await connect(control)

    let request = try await started { try await control.delete(blobId: Self.blob) }
    try reply(Self.typeDeleted, JSONObject(["blob": .string(Self.blob)]))

    let result = try await request.value
    guard case .success = result else {
      Issue.record("expected success, got \(result)")
      return
    }
  }

  @Test("should refuse a reply of another type")
  func otherReplyType() async throws {
    let control = blobControl()
    try await connect(control)

    let upload = try await started {
      try await control.requestUpload(ciphertextSize: Self.ctSize, transports: Self.both)
    }
    try reply(Self.typeDownloadGrant, Self.uploadGrant())
    let uploadResult = try await upload.value
    let delete = try await started { try await control.delete(blobId: Self.blob) }
    try reply("https://didcomm.org/navia/1.0/ice-servers", JSONObject(["blob": .string(Self.blob)]))

    #expect(try failure(uploadResult) == .badReply(.type))
    #expect(try failure(await delete.value) == .badReply(.type))
  }

  @Test("should refuse a reply body that is not a JSON object")
  func bodyNotAnObject() async throws {
    let control = blobControl()
    try await connect(control)

    let request = try await started {
      try await control.requestUpload(ciphertextSize: Self.ctSize, transports: Self.both)
    }
    correlator.onReply(
      connectionID: connectionID, requestID: lastID, type: Self.typeUploadGrant,
      body: #"["request_id"]"#)

    #expect(try failure(await request.value) == .badReply(.body))
  }

  /// Asks for an upload over `transports` and answers with `grant`; the failure it came to.
  func uploadAnswered(
    _ control: BlobControl, _ grant: JSONObject, _ transports: [BlobTransport] = both
  ) async throws -> BlobControlFailure {
    let request = try await started {
      try await control.requestUpload(ciphertextSize: Self.ctSize, transports: transports)
    }
    try reply(Self.typeUploadGrant, grant)
    return try failure(await request.value)
  }

  @Test("should refuse an upload grant that breaks the control rules, naming the member")
  func brokenUploadGrants() async throws {
    let control = blobControl()
    try await connect(control)
    let grant = Self.uploadGrant()
    let handle = Self.handle

    let cases: [(JSONObject, BlobControlFailure.Problem)] = [
      (grant.with("blob", nil), .blob),
      (grant.with("blob", .null), .blob),
      (grant.with("blob", .string(String(Self.blob.dropLast()))), .blob),
      (grant.with("blob", .string("0m2JeFP9JgrI1NtrYYWwSh")), .blob),
      (grant.with("blob", .integer(12)), .blob),
      (grant.with("transport", nil), .transport),
      (grant.with("transport", .string("gcs")), .transport),
      (grant.with("transport", .string("Relay")), .transport),
      (grant.with("transport", .string("s3")), .transport),
      (grant.with("url", nil), .url),
      (grant.with("url", .string("https://evil.example/blob/v1/\(handle)")), .url),
      (grant.with("url", .string("https://storage.googleapis.com/upload/storage/v1/b/x/o")), .url),
      (grant.with("url", .string("http://mediator.nyxchat.co/blob/v1/\(handle)")), .url),
      (grant.with("valid_for", .integer(0)), .validity),
      (grant.with("valid_for", .integer(-1)), .validity),
      (grant.with("valid_for", .integer(604_801)), .validity),
      (grant.with("valid_for", .string("120")), .validity),
      (grant.with("valid_for", .double(120.5)), .validity),
      (grant.with("valid_for", nil), .validity),
      (grant.with("retention_days", nil), .validity),
      (grant.with("retention_days", .integer(0)), .validity),
      (grant.with("retention_days", Self.raw("30.0")), .validity),
      (grant.with("valid_for", Self.raw("1e3")), .validity),
    ]
    for (broken, problem) in cases {
      #expect(
        try await uploadAnswered(control, broken) == .badReply(problem),
        "\(broken.serialized() ?? "")")
    }
  }

  @Test("should refuse a grant for a transport the request did not list")
  func unlistedTransport() async throws {
    let control = blobControl()
    try await connect(control)

    #expect(
      try await uploadAnswered(
        control, Self.uploadGrant().with("transport", .string("gcs")), Self.both)
        == .badReply(.transport))
  }

  @Test(
    "should refuse a relay grant whose url is anything but the relay path, or whose token is not 32 bytes"
  )
  func brokenRelayGrants() async throws {
    let control = blobControl()
    try await connect(control)
    let grant = Self.uploadGrant()
    let handle = Self.handle
    let token = Self.token

    let cases: [(JSONObject, BlobControlFailure.Problem)] = [
      (grant.with("url", .string("\(Self.mediator)/blob/v1/\(handle)")), .url),
      (grant.with("url", .string("https://evil.example/blob/v1/\(handle)")), .url),
      (grant.with("url", .string("/blob/v1/\(handle.dropFirst())")), .url),
      (grant.with("url", .string("/blob/v1/\(handle)?x=1")), .url),
      (grant.with("url", .string("/blob/v1/../orgs/abcdefghijklmn")), .url),
      (grant.with("token", nil), .token),
      (grant.with("token", .string(String(token.dropLast()))), .token),
      (grant.with("token", .string(String(token.dropLast()) + "p")), .token),
      (grant.with("token", .string("\(token.dropLast(2))\r\n")), .token),
    ]
    for (broken, problem) in cases {
      #expect(
        try await uploadAnswered(control, broken, Self.both) == .badReply(problem),
        "\(broken.serialized() ?? "")")
    }
  }

  @Test(
    "should refuse a download grant for another blob, another size or an expiry that is not whole days"
  )
  func brokenDownloadGrants() async throws {
    let control = blobControl()
    try await connect(control)
    let grant = Self.downloadGrant()

    let cases: [(JSONObject, BlobControlFailure.Problem)] = [
      (grant.with("blob", .string(Self.otherBlob)), .blob),
      (grant.with("ct_size", .integer(Self.ctSize + 1)), .ciphertextSize),
      (grant.with("ct_size", Self.raw("\(Self.ctSize).0")), .ciphertextSize),
      (grant.with("ct_size", nil), .ciphertextSize),
      (grant.with("expires_in", .integer(86_401)), .validity),
      (grant.with("expires_in", .integer(-86_400)), .validity),
      (grant.with("expires_in", nil), .validity),
      (grant.with("valid_for", .integer(0)), .validity),
      (Self.downloadGrant().with("token", nil), .token),
    ]
    for (broken, problem) in cases {
      let request = try await started {
        try await control.requestDownload(
          blobId: Self.blob, ciphertextSize: Self.ctSize, transports: Self.both)
      }
      try reply(Self.typeDownloadGrant, broken)
      #expect(
        try failure(await request.value) == .badReply(problem), "\(broken.serialized() ?? "")")
    }
  }

  @Test("should accept a download grant whose blob expires within the day")
  func expiresWithinTheDay() async throws {
    let control = blobControl()
    try await connect(control)

    let request = try await started {
      try await control.requestDownload(
        blobId: Self.blob, ciphertextSize: Self.ctSize, transports: Self.both)
    }
    try reply(Self.typeDownloadGrant, Self.downloadGrant().with("expires_in", .integer(0)))

    #expect(try await request.value.value?.expiresInSeconds == 0)
  }

  @Test("should refuse blob-deleted for another blob")
  func deletedOtherBlob() async throws {
    let control = blobControl()
    try await connect(control)

    let request = try await started { try await control.delete(blobId: Self.blob) }
    try reply(Self.typeDeleted, JSONObject(["blob": .string(Self.otherBlob)]))

    #expect(try failure(await request.value) == .badReply(.blob))
  }

  // MARK: - NACK codes

  @Test("should map every NACK code, with its retry, and read not_callable as unavailable")
  func nackCodes() async throws {
    let control = blobControl()
    try await connect(control)

    for code in NackCode.allCases {
      let retryAfter: Int64? = code.mayCarryRetryAfter ? 30 : nil
      let request = try await started {
        try await control.requestDownload(
          blobId: Self.blob, ciphertextSize: Self.ctSize, transports: Self.both)
      }
      nack(code, retryAfter)

      let expected: NackCode = code == .notCallable ? .unavailable : code
      #expect(
        try failure(await request.value)
          == .refused(code: expected, retryAfterSeconds: retryAfter), "\(code.rawValue)")
    }
  }

  @Test("should tell the caller what each NACK code means for the item")
  func nackRetries() {
    let expected: [NackCode: BlobRetry] = [
      .invalid: .never,
      .staleSession: .nextConnection,
      .replayed: .later,
      .forbidden: .never,
      .tooLarge: .never,
      .rateLimited: .later,
      .gone: .never,
      .paymentRequired: .never,
      .notCallable: .later,
      .unavailable: .later,
      // Ends with an update of the app, so the item waits for it
      .updateRequired: .later,
    ]

    #expect(Set(NackCode.allCases) == Set(expected.keys))
    for (code, retry) in expected {
      #expect(
        BlobControlFailure.refused(code: code, retryAfterSeconds: nil).retry == retry,
        "\(code.rawValue)")
    }
    #expect(BlobControlFailure.refused(code: .rateLimited, retryAfterSeconds: 60).retry == .later)
    #expect(BlobControlFailure.refused(code: .rateLimited, retryAfterSeconds: 61).retry == .never)
    #expect(
      BlobControlFailure.refused(code: .rateLimited, retryAfterSeconds: 3_600).retry == .never)
    #expect(
      BlobControlFailure.refused(code: .unavailable, retryAfterSeconds: 3_600).retry == .later)
  }

  // MARK: - The other control results

  @Test("should report a request with no answer within 10 s, and one whose connection ended")
  func unanswered() async throws {
    let control = blobControl()
    try await connect(control)

    let timedOut = try await started {
      try await control.requestUpload(ciphertextSize: Self.ctSize, transports: Self.both)
    }
    clock.advance(by: AppConstants.Mediator.controlReplyTimeout + .milliseconds(1))
    let unanswered = try failure(await timedOut.value)
    let lost = try await started {
      try await control.requestUpload(ciphertextSize: Self.ctSize, transports: Self.both)
    }
    correlator.onConnectionEnded(connectionID: connectionID)

    #expect(unanswered == .unanswered(connectionLost: false))
    #expect(unanswered.retry == .later)
    let ended = try failure(await lost.value)
    #expect(ended == .unanswered(connectionLost: true))
    #expect(ended.retry == .nextConnection)
  }

  @Test("should hand back each reason nothing was written")
  func notSentReasons() async throws {
    let control = blobControl()
    let correlator = correlator

    try await connect(control)
    lock.closing = true
    #expect(
      try failure(await control.requestUpload(ciphertextSize: Self.ctSize, transports: Self.both))
        == .notSent(.sessionClosing))
    lock.closing = false

    packer.answer { _ in .naviaClosed }
    #expect(
      try failure(await control.requestUpload(ciphertextSize: Self.ctSize, transports: Self.both))
        == .notSent(.naviaClosed))

    try await connect(control)
    packer.answer { _ in throw TestFailure("pack failed") }
    #expect(
      try failure(await control.requestUpload(ciphertextSize: Self.ctSize, transports: Self.both))
        == .notSent(.packFailed))

    try await connect(control)
    dids.did = nil
    #expect(
      try failure(await control.requestUpload(ciphertextSize: Self.ctSize, transports: Self.both))
        == .notSent(.noSocketDID))

    try await connect(control)
    writer.answer { _ in false }
    #expect(
      try failure(await control.requestUpload(ciphertextSize: Self.ctSize, transports: Self.both))
        == .notSent(.socketRefused))

    try await connect(control)
    writer.answer { _ in throw FrameTooLargeError(frameBytes: 800_000, limitBytes: 786_432) }
    #expect(
      try failure(await control.requestUpload(ciphertextSize: Self.ctSize, transports: Self.both))
        == .notSent(.frameTooLarge))

    try await connect(control)
    let id = connectionID
    packer.answer { _ in
      correlator.onConnectionEnded(connectionID: id)
      correlator.onAuthenticated(
        connectionID: id + 1, session: MediatorSession(nonce: "next", features: [.blob]))
      return .packed(Self.packed)
    }
    #expect(
      try failure(await control.requestUpload(ciphertextSize: Self.ctSize, transports: Self.both))
        == .notSent(.connectionChanged))
  }

  @Test("should tell the caller what each reason nothing was written means")
  func notSentRetries() {
    let expected: [ControlResult.Reason: BlobRetry] = [
      .notConnected: .nextConnection,
      .noSession: .nextConnection,
      .featureNotListed: .nextConnection,
      .sessionClosing: .nextConnection,
      .noSocketDID: .nextConnection,
      .naviaClosed: .nextConnection,
      .connectionChanged: .nextConnection,
      .packFailed: .later,
      .idInUse: .later,
      .socketRefused: .later,
      .frameTooLarge: .never,
    ]

    #expect(Set(ControlResult.Reason.allCases) == Set(expected.keys))
    for (reason, retry) in expected {
      #expect(BlobControlFailure.notSent(reason).retry == retry, "\(reason.rawValue)")
    }
    #expect(BlobControlFailure.badReply(.url).retry == .later)
    #expect(BlobControlFailure.invalidRequest.retry == .never)
  }

  @Test("should hand a cancelled caller its cancellation and leave no waiter")
  func cancellation() async throws {
    let control = blobControl()
    try await connect(control)

    let waiting = try await started {
      try await control.requestUpload(ciphertextSize: Self.ctSize, transports: Self.both)
    }
    #expect(correlator.pendingCount == 1)
    waiting.cancel()

    await #expect(throws: CancellationError.self) { try await waiting.value }
    #expect(await waitUntil { correlator.pendingCount == 0 })

    let packing = TestGate()
    packer.answer { _ in
      packing.open()
      try await awaitCancellation()
    }
    let packingRequest = Task { try await control.delete(blobId: Self.blob) }
    try await packing.wait()
    packingRequest.cancel()
    await #expect(throws: CancellationError.self) { try await packingRequest.value }
  }

  // MARK: - Logs and strings

  @Test(
    "should keep blob ids, URLs, handles, tokens, the nonce and request ids out of every log line and string"
  )
  func nothingSecretLogged() async throws {
    let control = blobControl()
    try await connect(control)

    var strings: [String] = []
    var ids: [String] = []
    do {
      let request = try await started {
        try await control.requestUpload(ciphertextSize: Self.ctSize, transports: Self.both)
      }
      ids.append(lastID)
      try reply(Self.typeUploadGrant, Self.uploadGrant())
      let result = try await request.value
      strings += [result.description, String(reflecting: result)]
      if let value = result.value { strings += [value.description, String(reflecting: value)] }
    }
    let download = try await started {
      try await control.requestDownload(
        blobId: Self.blob, ciphertextSize: Self.ctSize, transports: Self.both)
    }
    ids.append(lastID)
    try reply(Self.typeDownloadGrant, Self.downloadGrant())
    let downloaded = try await download.value
    strings += [downloaded.description, String(reflecting: downloaded)]
    if let value = downloaded.value { strings += [value.description, String(reflecting: value)] }
    let bad = try await started {
      try await control.requestUpload(ciphertextSize: Self.ctSize, transports: Self.both)
    }
    ids.append(lastID)
    try reply(
      Self.typeUploadGrant,
      Self.uploadGrant().with("url", .string("https://evil.example/\(Self.token)")))
    let refused = try await bad.value
    strings += [refused.description, String(reflecting: refused)]

    let lines = sink.messages
    #expect(!lines.isEmpty)
    let secrets =
      [
        Self.blob, "evil.example",
        Self.handle, Self.token, Self.nonce,
      ] + ids
    for secret in secrets {
      #expect(!lines.contains { $0.contains(secret) }, "\(secret) reached the log: \(lines)")
      #expect(!strings.contains { $0.contains(secret) }, "\(secret) in a string: \(strings)")
    }
  }

  @Test("should build each body as a copy, leaving nothing of one request in the next")
  func bodiesAreCopies() async throws {
    let control = blobControl()
    try await connect(control)

    _ = try await started {
      try await control.requestUpload(ciphertextSize: Self.ctSize, transports: Self.both)
    }
    _ = try await started { try await control.delete(blobId: Self.blob) }

    let bodies = packer.plaintexts.compactMap { $0.opt("body")?.objectValue }
    try #require(bodies.count == 2)
    #expect(!bodies[1].has("ct_size"))
    #expect(
      bodies[0].opt("transports")?.arrayValue?.serialized()
        == JSONArray(["relay"]).serialized())
  }
}
