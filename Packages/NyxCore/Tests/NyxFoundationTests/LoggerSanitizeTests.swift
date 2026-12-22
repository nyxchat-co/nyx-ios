import Foundation
import Testing
import os

@testable import NyxFoundation

/// The port of nyx-android's `LoggerSanitizeTest`: `LogSanitizer.sanitize(_:)`, the last line of
/// defence that keeps DIDs, nonces, message bodies and credentials out of the log, case for case.
///
/// These assert the redaction contract itself. They are not a licence to log secrets: call sites
/// are still expected to keep sensitive values out of the message they hand over.
struct LoggerSanitizeTests {
  static let smallStackBytes = 256 * 1_024

  private func sanitize(_ message: String) -> String { LogSanitizer.sanitize(message) }

  // MARK: - DIDs

  @Test("should truncate a peer DID to its first twelve characters")
  func truncatesPeerDID() {
    // Given a full did:peer identifier as Navia produces them
    let message = "Packing message for did:peer:2.Ez6LSghwSEmVQKmpNXcgLwzPrsHvbNbxJKQNvg"

    // When
    let sanitized = sanitize(message)

    // Then the method prefix survives for diagnosis, the key material does not
    #expect(sanitized == "Packing message for did:peer:2.E…")
    #expect(!sanitized.contains("Ez6LSghwSEmVQKmp"))
  }

  @Test("should truncate every DID when a message carries more than one")
  func truncatesEveryDID() {
    // Given a sender and a recipient in the same line
    let message = "did:key:z6MkhaXgBZDvotDkL5257faizt -> did:peer:2.Ez6LSghwSEmVQKmpNXcg"

    // When
    let sanitized = sanitize(message)

    // Then both are cut down
    #expect(sanitized == "did:key:z6Mk… -> did:peer:2.E…")
  }

  @Test("should leave a DID shorter than the prefix length untouched")
  func leavesShortDID() {
    // Given a DID with no material left to hide, no misleading ellipsis is appended
    #expect(sanitize("did:ex:a") == "did:ex:a")
  }

  // MARK: - Nonces and key material

  @Test("should redact a thirty two character hex nonce")
  func redactsHexNonce() {
    // Given a 128-bit nonce rendered as hex
    let message = "Derived nonce a1b2c3d4e5f60718293a4b5c6d7e8f90 for envelope"

    // When
    let sanitized = sanitize(message)

    // Then
    #expect(sanitized == "Derived nonce [REDACTED] for envelope")
  }

  @Test("should redact a sixty four character hex key")
  func redactsHexKey() {
    // Given a 256-bit key - longer hex runs are covered by the same rule
    let key = "a1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f90"

    // When
    let sanitized = sanitize("seed material \(key)")

    // Then
    #expect(!sanitized.contains(key))
    #expect(sanitized.contains("[REDACTED]"))
  }

  @Test("should leave a short hex run alone")
  func leavesShortHexRun() {
    // Given 21 hex characters - below the 22-character base64url threshold, so it is ordinary
    // diagnostics
    let message = "trace a1b2c3d4e5f60718293"

    // When / Then
    #expect(sanitize(message) == message)
  }

  // MARK: - Blob ids, handles, keys and grants (docs/protocols/attachments.md, "Mediator control
  // frames and transport")

  @Test("should redact a base64url run of twenty two characters")
  func redactsBase64URLRun() {
    // Given a blob id: base64url of 16 bytes
    #expect(sanitize("blob 0m2JeFP9JgrI1NtrYYWwSg fetched") == "blob [REDACTED] fetched")
  }

  @Test("should keep an exception's type name, which is what triage reads")
  func keepsTypeNames() {
    let message =
      "App lock cleanup failed: TimeoutCancellationException, SSLPeerUnverifiedException, "
      + "StackOverflowError"

    #expect(sanitize(message) == message)
  }

  @Test("should still redact a base64url run that only ends like a type name")
  func redactsRunEndingLikeTypeName() {
    #expect(sanitize("0m2JeFP9JgrI1NtrYYWwSgException") == "[REDACTED]")
    #expect(sanitize("Zq3k_9LmNoPqRsTuVwXy12Error") == "[REDACTED]")
  }

  @Test("should leave a base64url run of twenty one characters alone")
  func leavesShortBase64URLRun() {
    let message = "trace 0m2JeFP9JgrI1NtrYYWwS"

    #expect(sanitize(message) == message)
  }

  @Test(
    "should redact a base64url key or token of forty three characters with dashes and underscores"
  )
  func redactsBase64URLKeys() {
    let message =
      "grant IbGtcPcjVvHvyEq8xfIIUx4tg0igtWQRKUkVQk8K1Cc and "
      + "eE32g8w87jw06pmft45JT61b-NaNkssqsFg0fl56Mdc"

    #expect(sanitize(message) == "grant [REDACTED] and [REDACTED]")
  }

  @Test("should redact a UUID request id")
  func redactsUUID() {
    #expect(sanitize("answered 7a877a9b-64b4-4a4c-bee8-208da66243fe") == "answered [REDACTED]")
  }

  @Test("should redact a relay handle inside a path")
  func redactsRelayHandle() {
    #expect(sanitize("PUT /blob/v1/ls4mZPN6trddg7k7TcC_39") == "PUT /blob/v1/[REDACTED]")
  }

  @Test("should redact the value of every JSON-quoted secret name, short or long")
  func redactsJSONSecretMembers() {
    #expect(sanitize(#"{"key":"short"}"#) == #"{"key":"[REDACTED]"}"#)
    #expect(sanitize(#"{"token" : "t0k"}"#) == #"{"token":"[REDACTED]"}"#)
    #expect(sanitize(#"{"url":"/blob/v1/x"}"#) == #"{"url":"[REDACTED]"}"#)
    #expect(sanitize(#"{"upload_id":"AB-cd"}"#) == #"{"upload_id":"[REDACTED]"}"#)
    #expect(sanitize(#"{"blob":"b1","n":1}"#) == #"{"blob":"[REDACTED]","n":1}"#)
    #expect(sanitize(#"{"digest":"d"}"#) == #"{"digest":"[REDACTED]"}"#)
    #expect(sanitize(#"{"nonce":"n"}"#) == #"{"nonce":"[REDACTED]"}"#)
    #expect(sanitize(#"{"session":"s"}"#) == #"{"session":"[REDACTED]"}"#)
  }

  @Test("should redact a JSON-quoted value that carries escaped quotes, and a non-string value")
  func redactsEscapedAndScalarJSONValues() {
    #expect(sanitize(#"{"token":"a\"b\\","v":1}"#) == #"{"token":"[REDACTED]","v":1}"#)
    #expect(sanitize(#"{"key":12345}"#) == #"{"key":"[REDACTED]"}"#)
  }

  @Test("should match JSON-quoted names regardless of case")
  func matchesJSONNamesInAnyCase() {
    #expect(sanitize(#"{"URL":"https://x"}"#) == #"{"URL":"[REDACTED]"}"#)
  }

  @Test("should redact the query of a URL, where signatures and upload ids travel")
  func redactsURLQuery() {
    let message =
      "GET https://storage.googleapis.com/nyx/o?uploadType=resumable&X-Goog-Credential=sa%40p.iam"
      + "&X-Goog-Expires=120 failed"

    #expect(sanitize(message) == "GET https://storage.googleapis.com/nyx/o?[REDACTED] failed")
  }

  @Test("should redact an unquoted upload id")
  func redactsUnquotedUploadID() {
    #expect(sanitize("resume upload_id=AB12") == "resume [REDACTED]")
  }

  @Test("should leave no blob id, key, URL, upload id or token of a grant reply")
  func redactsGrantReply() {
    // Given the blob-upload-grant of docs/protocols/attachments.md, "Mediator control frames and
    // transport", as a reply body would carry it
    let reply =
      #"{"request_id":"7a877a9b-64b4-4a4c-bee8-208da66243fe","blob":"0m2JeFP9JgrI1NtrYYWwSg","#
      + #""transport":"gcs","#
      + #""url":"https://storage.googleapis.com/upload/storage/v1/b/nyx-blobs/o?"#
      + #"uploadType=resumable&upload_id=ABPtcPoAx1","valid_for":518400,"retention_days":30}"#
    let relay =
      #"{"request_id":"r-1","blob":"iy7Z1u_E9jHEhjwiMU7tpg","transport":"relay","#
      + #""url":"/blob/v1/Zq3k_9LmNoPqRsTuVwXy12","#
      + #""token":"ls4mZPN6trddg7k7TcC_39Rly5d0VH5zWJ1BNJo8lEo","valid_for":86400}"#

    // When
    let sanitized = sanitize(reply) + sanitize(relay)

    // Then
    for secret in [
      "7a877a9b-64b4-4a4c-bee8-208da66243fe",
      "0m2JeFP9JgrI1NtrYYWwSg",
      "iy7Z1u_E9jHEhjwiMU7tpg",
      "storage.googleapis.com",
      "upload_id=",
      "ABPtcPoAx1",
      "/blob/v1/",
      "Zq3k_9LmNoPqRsTuVwXy12",
      "ls4mZPN6trddg7k7TcC_39Rly5d0VH5zWJ1BNJo8lEo",
    ] {
      #expect(!sanitized.contains(secret), "\(secret) survived: \(sanitized)")
    }
  }

  @Test("should leave no blob id, key or digest of a descriptor")
  func redactsDescriptor() {
    // Given the descriptor body of docs/protocols/attachments.md, "Descriptor:
    // `navia-media/1.0/attachment`"
    let descriptor =
      #"{"v":1,"text":"The second page is the one I meant.","items":[{"kind":"image","#
      + #""media_type":"image/jpeg","#
      + #""blob":"0m2JeFP9JgrI1NtrYYWwSg","alg":"nyx-blob-1","#
      + #""key":"IbGtcPcjVvHvyEq8xfIIUx4tg0igtWQRKUkVQk8K1Cc","#
      + #""digest":"0EzqLI0KSMAXuh09IQHD1nDfY5H7837mUxm8pQ0jLzc","size":482113,"#
      + #""padded_size":483328,"width":1920,"height":1440},"#
      + #"{"kind":"file","media_type":"application/pdf","filename":"Q3 report.pdf","#
      + #""blob":"iy7Z1u_E9jHEhjwiMU7tpg","alg":"nyx-blob-1","#
      + #""key":"eE32g8w87jw06pmft45JT61b-NaNkssqsFg0fl56Mdc","#
      + #""digest":"vliIjxcud2JJAaIEwZgq-SwF3GKgXbMoOl8RdOZaros","size":30000,"#
      + #""padded_size":30720}]}"#

    // When
    let sanitized = sanitize(descriptor)

    // Then
    for secret in [
      "0m2JeFP9JgrI1NtrYYWwSg",
      "iy7Z1u_E9jHEhjwiMU7tpg",
      "IbGtcPcjVvHvyEq8xfIIUx4tg0igtWQRKUkVQk8K1Cc",
      "eE32g8w87jw06pmft45JT61b-NaNkssqsFg0fl56Mdc",
      "0EzqLI0KSMAXuh09IQHD1nDfY5H7837mUxm8pQ0jLzc",
      "vliIjxcud2JJAaIEwZgq-SwF3GKgXbMoOl8RdOZaros",
    ] {
      #expect(!sanitized.contains(secret), "\(secret) survived: \(sanitized)")
    }
  }

  @Test("should still truncate a DID rather than redact its key material wholesale")
  func truncatesDIDBeforeBase64URLRule() {
    // The base64url rule runs after the DID truncation, so a DID keeps its method prefix
    #expect(
      sanitize("did:peer:2.Ez6LSghwSEmVQKmpNXcgLwzPrsHvbNbxJKQNvg and 0m2JeFP9JgrI1NtrYYWwSg")
        == "did:peer:2.E… and [REDACTED]"
    )
  }

  // MARK: - Message bodies

  @Test("should redact everything after a body marker")
  func redactsAfterBodyMarker() {
    // Given a plaintext DIDComm body spilled into a log line
    let message = "Unpacked message body: meet me at the usual place"

    // When
    let sanitized = sanitize(message)

    // Then
    #expect(sanitized == "Unpacked message [REDACTED]")
  }

  @Test("should redact a JSON body field")
  func redactsJSONBody() {
    // Given the JSON shape UniFFI hands back
    let message = #"{"id":"abc","body":"meet me at the usual place"}"#

    // When
    let sanitized = sanitize(message)

    // Then nothing of the body survives
    #expect(!sanitized.contains("meet me"))
    #expect(sanitized.contains("[REDACTED]"))
  }

  @Test("should redact a capitalised Body marker")
  func redactsCapitalisedBodyMarker() {
    // Given the header-style spelling
    #expect(sanitize("Body: sensitive contents") == "[REDACTED]")
  }

  @Test("should redact body contents that span multiple lines")
  func redactsMultilineBody() {
    // Given a multi-line body, redaction runs to the end rather than stopping at the newline
    let message = "body: first line\nsecond line\nthird line"

    // When
    let sanitized = sanitize(message)

    // Then
    #expect(sanitized == "[REDACTED]")
    #expect(!sanitized.contains("second line"))
  }

  // MARK: - Credentials

  @Test("should redact a six digit PIN")
  func redactsPIN() {
    #expect(sanitize("User entered 123456") == "User entered [REDACTED]")
  }

  @Test("should redact token password and secret values")
  func redactsTokenPasswordAndSecret() {
    #expect(sanitize("Authorization token=abc123xyz") == "Authorization [REDACTED]")
    #expect(sanitize("password: hunter2") == "[REDACTED]")
    #expect(sanitize("secret = swordfish") == "[REDACTED]")
  }

  @Test("should redact key and seed values")
  func redactsKeyAndSeed() {
    #expect(sanitize("routing key: Z6MkhaXgBZDvotDk") == "routing [REDACTED]")
    #expect(sanitize("seed=0011223344556677") == "[REDACTED]")
  }

  @Test("should leave a message with no sensitive data unchanged")
  func leavesOrdinaryMessage() {
    // Given an ordinary diagnostic line
    let message = "Navia initialized successfully"

    // When / Then
    #expect(sanitize(message) == message)
  }

  @Test("should leave an empty message unchanged")
  func leavesEmptyMessage() {
    #expect(sanitize("") == "")
  }

  // MARK: - Long messages

  // The growth is the bound under test: the best of five runs on n characters against 8n keeps a
  // loaded machine's noise out of the ratio. Linear work gives about 8x, quadratic about 64x, so
  // 24x tells them apart; the test limit only stops a hang.
  private func growthRatio(of make: (Int) -> String) -> Double {
    func best(_ n: Int) -> Double {
      let message = make(n)
      let clock = ContinuousClock()
      return (0..<5).map { _ in
        let elapsed = clock.measure { _ = sanitize(message) }
        return Double(elapsed.components.attoseconds) / 1e18 + Double(elapsed.components.seconds)
      }.min()!
    }
    return best(200_000) / max(best(25_000), 1e-9)
  }

  @Test(
    "should sanitize a JSON member value of two hundred thousand characters, and the exception that echoes it",
    .timeLimit(.minutes(1))
  )
  func sanitizesLongJSONValue() {
    // Given what a decoder echoes when a peer puts an object where a string belongs
    let message = #"{"url":""# + String(repeating: "a", count: 200_000) + #""}"#

    // When
    let sanitized = sanitize(message)
    let described = LogSanitizer.describeError(IllegalStateException(message))

    // Then the cut falls inside the value, whose run goes with it, and the open value is redacted
    #expect(sanitized == #"{"url":"[REDACTED]"…"#)
    #expect(described == #"IllegalStateException: {"url":"[REDACTED]"…"#)
    #expect(growthRatio { #"{"url":""# + String(repeating: "a", count: $0) + #""}"# } < 24)
  }

  @Test(
    "should sanitize a token of two hundred thousand characters of repeated http schemes without backtracking",
    .timeLimit(.minutes(1))
  )
  func sanitizesRepeatedSchemesInBoundedTime() {
    // Given a token every scheme of which the URL pattern starts from and reads to the end
    let message = String(repeating: "http://", count: 200_000 / 7)

    // When
    let sanitized = sanitize(message)

    // Then
    #expect(sanitized.utf16.count <= LogSanitizer.maxMessageLength + 1)
    #expect(sanitized.hasSuffix("…"))
    #expect(growthRatio { String(repeating: "http://", count: $0 / 7) } < 24)
  }

  @Test("should read a JSON string value as long as the limit allows on a small stack")
  func readsLongJSONValueOnSmallStack() throws {
    // Given escaped slashes, as a JSON encoder writes a URL, between runs of plain characters,
    // short of the limit so the whole value reaches the pattern
    let message = #"{"url":""# + String(repeating: #"abc\/"#, count: 780) + #"","n":1}"#
    #expect(message.utf16.count <= LogSanitizer.maxMessageLength)

    // When
    let sanitized = try onSmallStack { LogSanitizer.sanitize(message) }

    // Then
    #expect(sanitized == #"{"url":"[REDACTED]","n":1}"#)
  }

  @Test(
    "should cut a message over the limit and end it in an ellipsis, and leave one at the limit whole"
  )
  func cutsOverLimitOnly() {
    let atLimit = String(repeating: "word ", count: LogSanitizer.maxMessageLength / 5)

    #expect(sanitize(atLimit) == atLimit)
    #expect(sanitize(atLimit + String(repeating: "word ", count: 1_000)) == atLimit + "…")
  }

  @Test(
    "should drop the head of a secret the cut falls inside, and keep a word that ends at the cut"
  )
  func dropsHeadOfCutSecret() {
    // Given ten characters before the cut: of a blob id, or a whole word
    let filler = String(repeating: " ", count: LogSanitizer.maxMessageLength - 10)

    // When / Then the head of the blob id, too short to be recognised, goes
    #expect(sanitize(filler + "0m2JeFP9JgrI1NtrYYWwSg fetched") == filler + "…")
    #expect(sanitize(filler + "attachment failed") == filler + "attachment…")
  }

  @Test("should redact a JSON string value the cut leaves open, a backslash last included")
  func redactsValueLeftOpenByCut() {
    // Given a cut right after a backslash of a URL a JSON encoder escaped, and one inside a relay
    // handle
    let heads = [
      (#"{"url":"https:\/\/storage.googleapis.com\/upload\"#, #"/storage\/v1"}"#),
      (#"{"url":"/blob/v1/Zq3k"#, #"_9LmNoPqRsTuVwXy12"}"#),
    ]

    for (head, tail) in heads {
      let filler = String(repeating: " ", count: LogSanitizer.maxMessageLength - head.utf16.count)

      // When
      let sanitized = sanitize(filler + head + tail)

      // Then
      #expect(sanitized == filler + #"{"url":"[REDACTED]"…"#, "\(head)")
    }
  }

  // MARK: - Throwables

  @Test("should sanitize the exception message when describing a throwable")
  func describesErrorSanitized() {
    // Given an error whose message carries a DID, as a decoder and a Navia error routinely do
    let error = IllegalStateException("pack failed for did:peer:2.Ez6LSghwSEmVQKmp")

    // When
    let described = LogSanitizer.describeError(error)

    // Then the type survives for triage, the identifier does not
    #expect(described == "IllegalStateException: pack failed for did:peer:2.E\u{2026}")
  }

  @Test("should redact a message body carried in an exception message")
  func describesErrorWithBodyRedacted() {
    // Given a parser echoing the offending document back
    let error = IllegalArgumentException("bad value at body: meet me at the docks")

    // When
    let described = LogSanitizer.describeError(error)

    // Then
    #expect(described == "IllegalArgumentException: bad value at [REDACTED]")
    #expect(!described.contains("docks"))
  }

  @Test("should describe a throwable with no message by type alone")
  func describesErrorWithoutMessage() {
    // Given an error with no message, no dangling separator is emitted
    #expect(LogSanitizer.describeError(NullPointerException()) == "NullPointerException")
  }

  // MARK: - iOS only

  @Test("a cut that would split a surrogate pair drops its first half too")
  func cutDoesNotSplitSurrogatePair() {
    // Given an emoji (two UTF-16 code units) across the cut
    let filler = String(repeating: " ", count: LogSanitizer.maxMessageLength - 1)

    // When / Then no lone surrogate or replacement character is left before the ellipsis
    #expect(sanitize(filler + "😀 and more") == filler + "…")
  }

  @Test("counts the limit in UTF-16 code units, as Android's String.length does")
  func countsLimitInUTF16() {
    // Given 2,000 emoji: 2,000 characters, 4,000 UTF-16 code units, at the limit
    let atLimit = String(repeating: "😀", count: LogSanitizer.maxMessageLength / 2)

    #expect(sanitize(atLimit) == atLimit)
    #expect(sanitize(atLimit + "😀") == atLimit + "…")
  }

  @Test("describes an error by its LocalizedError description, then by the description it writes")
  func describesErrorMessageSources() {
    struct Localized: LocalizedError {
      var errorDescription: String? { "token=abc failed" }
    }
    struct Described: Error, CustomStringConvertible {
      var description: String { "pack failed for did:peer:2.Ez6LSghwSEmVQKmp" }
    }
    struct DebugDescribed: Error, CustomDebugStringConvertible {
      var debugDescription: String { "secret=abc rejected" }
    }
    enum Refusal: Error, CustomStringConvertible {
      case refused(nonce: [UInt8])
      var description: String { "refused by the relay" }
    }

    #expect(LogSanitizer.describeError(Localized()) == "Localized: [REDACTED] failed")
    #expect(
      LogSanitizer.describeError(Described()) == "Described: pack failed for did:peer:2.E…"
    )
    #expect(LogSanitizer.describeError(DebugDescribed()) == "DebugDescribed: [REDACTED] rejected")
    #expect(
      LogSanitizer.describeError(Refusal.refused(nonce: [UInt8](repeating: 7, count: 12)))
        == "Refusal: refused by the relay"
    )
  }

  @Test("describes an error that writes no description by its case alone, never its values")
  func describesReflectedErrorByCase() {
    // Given errors declared without a description, whose description Swift would reflect from
    // the key, the nonce, the plaintext and the DID they hold
    enum Failure: Error {
      case timeout
      case refused(String)
      case unwrapFailed(wrappedKey: [UInt8])
      case badNonce([UInt8])
    }
    struct Rejected: Error {
      let nonce: [UInt8]
      let plaintext: String
    }
    final class Aborted: Error {
      let peer = "did:peer:2.Ez6LSghwSEmVQKmp"
    }
    let key = [UInt8](repeating: 7, count: 32)

    // When
    let described = [
      LogSanitizer.describeError(Failure.timeout),
      LogSanitizer.describeError(Failure.refused("did:peer:2.Ez6LSghwSEmVQKmp")),
      LogSanitizer.describeError(Failure.unwrapFailed(wrappedKey: key)),
      LogSanitizer.describeError(Failure.badNonce(Array(key.prefix(12)))),
      LogSanitizer.describeError(Rejected(nonce: key, plaintext: "meet me at the docks")),
      LogSanitizer.describeError(Aborted()),
      LogSanitizer.describeError(CancellationError()),
    ]

    // Then only the type and the case are written
    #expect(
      described == [
        "Failure: timeout",
        "Failure: refused",
        "Failure: unwrapFailed",
        "Failure: badNonce",
        "Rejected",
        "Aborted",
        "CancellationError",
      ]
    )
    #expect(described.allSatisfy { !$0.contains("7, 7") })
  }

  @Test("should redact a byte array written in decimal, as Swift writes a [UInt8] or an [Int8]")
  func redactsDecimalByteArray() {
    // Given a 12-byte nonce, a 32-byte key behind a key name, and signed bytes
    let nonce: [UInt8] = [12, 200, 3, 44, 255, 0, 91, 16, 7, 128, 64, 33]
    let key = [UInt8](repeating: 7, count: 32)
    let signed: [Int8] = [-12, 100, -3, 44, -128, 0, 91, 16]

    // When / Then no byte survives; the key rule still takes its name's value afterwards
    #expect(sanitize("sealed with nonce \(nonce)") == "sealed with nonce [REDACTED]")
    #expect(
      sanitize("unwrapFailed(wrappedKey: \(key))") == "unwrapFailed(wrapped[REDACTED]"
    )
    #expect(sanitize("signature \(signed) rejected") == "signature [REDACTED] rejected")
  }

  @Test("should leave a short list of small numbers, and a list of larger numbers, alone")
  func leavesShortOrNonByteList() {
    // Given seven elements, one fewer than a byte array is read as, and numbers past three digits
    let messages = [
      "retry delays [1, 2, 4, 8, 16, 32, 64]",
      "ports [1000, 2000, 3000, 4000, 5000, 6000, 7000, 8000]",
    ]

    for message in messages {
      #expect(sanitize(message) == message)
    }
  }

  @Test("should redact a byte array the cut leaves open, however few elements are left")
  func redactsByteArrayLeftOpenByCut() {
    // Given a cut inside the fourth element of a 32-byte key
    let head = "nonce [200, 200, 200, 2"
    let filler = String(repeating: " ", count: LogSanitizer.maxMessageLength - head.utf16.count)
    let message = filler + "nonce \([UInt8](repeating: 200, count: 32))"

    // When / Then the element the cut splits goes, and the three before it are redacted
    #expect(sanitize(message) == filler + "nonce [REDACTED]…")
  }

  @Test("should redact bytes an error's LocalizedError description reflects")
  func describesLocalizedReflectionWithoutBytes() {
    // Given an error whose errorDescription is its reflection, as UniFFI generates for a Navia
    // error
    enum BindingError: LocalizedError {
      case sealFailed(nonce: [UInt8])
      var errorDescription: String? { String(reflecting: self) }
    }
    let nonce = [UInt8](repeating: 7, count: 24)

    // When
    let described = LogSanitizer.describeError(BindingError.sealFailed(nonce: nonce))

    // Then
    #expect(described.hasPrefix("BindingError: "))
    #expect(described.hasSuffix("sealFailed(nonce: [REDACTED])"))
    #expect(!described.contains("7, 7"))
  }

  @Test("describes an AppError by its Android class name and its message")
  func describesAppError() {
    #expect(
      LogSanitizer.describeError(AppError.networkError())
        == "NetworkError: Network connection error"
    )
    #expect(
      LogSanitizer.describeError(AppError.cryptoError(message: "unwrap failed seed=00ff"))
        == "CryptoError: unwrap failed [REDACTED]"
    )
  }

  /// Runs `body` on a thread with a `smallStackBytes` stack, where a pattern that recursed once
  /// per character would overflow within a few hundred, and hands back its result.
  private func onSmallStack(_ body: @escaping @Sendable () -> String) throws -> String {
    let result = OSAllocatedUnfairLock<String?>(initialState: nil)
    let done = DispatchSemaphore(value: 0)
    let thread = Thread {
      let value = body()
      result.withLock { $0 = value }
      done.signal()
    }
    thread.stackSize = Self.smallStackBytes
    thread.start()
    #expect(done.wait(timeout: .now() + 60) == .success)
    return try #require(result.withLock { $0 })
  }
}

/// Stand-ins for the Kotlin exceptions the Android tests describe, named as they are so the
/// expected text is the Android one.
struct IllegalStateException: Error, CustomStringConvertible {
  let description: String

  init(_ message: String) {
    description = message
  }
}

struct IllegalArgumentException: Error, CustomStringConvertible {
  let description: String

  init(_ message: String) {
    description = message
  }
}

struct NullPointerException: Error {}
