import Testing

@testable import NyxFoundation

/// The port of nyx-android's `LoggerBlobRedactionTest`: what reaches the log when a grant reply
/// or a descriptor is handed to `NyxLog` by mistake (`docs/protocols/attachments.md`, "Mediator
/// control frames and transport"). The levels that write in release builds (`warning`, `error`,
/// `security`) write no blob id, key, URL, upload id or token, and neither do `debug`, `info` and
/// `verbose` in a debug build.
///
/// Android checks the debug levels in whichever variant the test runs in; here each test runs
/// with the debug levels on, as in a debug build, and off, as in a release build.
struct LoggerBlobRedactionTests {
  static let secrets = [
    "7a877a9b-64b4-4a4c-bee8-208da66243fe",
    "0m2JeFP9JgrI1NtrYYWwSg",
    "storage.googleapis.com/upload",
    "ABPtcPoAx1",
    "Zq3k_9LmNoPqRsTuVwXy12",
    "ls4mZPN6trddg7k7TcC_39Rly5d0VH5zWJ1BNJo8lEo",
    "IbGtcPcjVvHvyEq8xfIIUx4tg0igtWQRKUkVQk8K1Cc",
    "0EzqLI0KSMAXuh09IQHD1nDfY5H7837mUxm8pQ0jLzc",
    "X-Goog-Signature",
  ]

  static let grant =
    #"{"request_id":"7a877a9b-64b4-4a4c-bee8-208da66243fe","blob":"0m2JeFP9JgrI1NtrYYWwSg","#
    + #""transport":"gcs","#
    + #""url":"https://storage.googleapis.com/upload/storage/v1/b/nyx-blobs/o?"#
    + #"uploadType=resumable&upload_id=ABPtcPoAx1","valid_for":518400}"#
  static let relayGrant =
    #"{"request_id":"r-1","blob":"0m2JeFP9JgrI1NtrYYWwSg","transport":"relay","#
    + #""url":"/blob/v1/Zq3k_9LmNoPqRsTuVwXy12","#
    + #""token":"ls4mZPN6trddg7k7TcC_39Rly5d0VH5zWJ1BNJo8lEo","valid_for":1800}"#
  static let descriptor =
    #"{"v":1,"items":[{"kind":"image","media_type":"image/jpeg","#
    + #""blob":"0m2JeFP9JgrI1NtrYYWwSg","alg":"nyx-blob-1","#
    + #""key":"IbGtcPcjVvHvyEq8xfIIUx4tg0igtWQRKUkVQk8K1Cc","#
    + #""digest":"0EzqLI0KSMAXuh09IQHD1nDfY5H7837mUxm8pQ0jLzc","size":1,"padded_size":1}]}"#
  static let signedURL =
    "https://storage.googleapis.com/nyx-blobs/b/0m2JeFP9JgrI1NtrYYWwSg?"
    + "X-Goog-Algorithm=GOOG4-RSA-SHA256&X-Goog-Signature=0a1b2c"

  static let texts = [grant, relayGrant, descriptor, signedURL]

  private func assertNoSecretLogged(_ sink: RecordingSink) {
    let lines = sink.entries.map(\.message)
    #expect(!lines.isEmpty, "nothing was logged")
    for secret in Self.secrets {
      #expect(!lines.contains { $0.contains(secret) }, "\(secret) reached the log: \(lines)")
    }
  }

  @Test(
    "should write no secret of a grant, a descriptor or a signed URL at the levels release builds keep",
    arguments: [true, false]
  )
  func releaseLevelsWriteNoSecret(debugLevelsEnabled: Bool) {
    let sink = RecordingSink()
    let log = NyxLog(.attachments, sink: sink, debugLevelsEnabled: debugLevelsEnabled)

    for text in Self.texts {
      log.warning("reply \(text)")
      log.error("reply \(text)")
      log.security("reply \(text)")
    }

    assertNoSecretLogged(sink)
  }

  @Test(
    "should write no secret carried by a throwable's message into the line",
    arguments: [true, false]
  )
  func errorsWriteNoSecret(debugLevelsEnabled: Bool) {
    // Every build folds the error into the line through describeError, so the line is all there
    // is to check
    let sink = RecordingSink()
    let log = NyxLog(.attachments, sink: sink, debugLevelsEnabled: debugLevelsEnabled)

    log.warning(
      "transfer failed",
      error: IllegalStateException("bad grant \(Self.grant) at \(Self.signedURL)")
    )
    log.error("transfer failed", error: IllegalStateException("bad grant \(Self.relayGrant)"))

    assertNoSecretLogged(sink)
  }

  @Test("should write no secret at the debug levels of a debug build", arguments: [true, false])
  func debugLevelsWriteNoSecret(debugLevelsEnabled: Bool) {
    let sink = RecordingSink()
    let log = NyxLog(.attachments, sink: sink, debugLevelsEnabled: debugLevelsEnabled)

    for text in Self.texts {
      log.debug("reply \(text)")
      log.info("reply \(text)")
      log.verbose("reply \(text)")
    }

    if debugLevelsEnabled {
      assertNoSecretLogged(sink)
    } else {
      #expect(sink.entries.isEmpty, "release builds write no debug line")
    }
  }
}
