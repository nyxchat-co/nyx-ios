import Foundation
import Testing

/// The ratchet over what the app's sources write to a log, a banner or a state: no error's text,
/// since Navia's can quote a DID, a key or a path, and a framework's can quote a URL or a name.
/// nyx-android keeps this by hand, line by line; here the sources are scanned, so a new line that
/// breaks it fails the build of the tests.
///
/// - A log call passes no `error:` argument: `NyxLog` folds the error's text into the line, which
///   only its own tests and a sanitiser stand behind. A line names the error's type
///   (`errorTypeName(_:)`), as Android logs `javaClass.simpleName`.
/// - No string interpolates an error, or a property of it that holds text, as it is, and none
///   reflects one through `String(describing:)`.
/// - A log call never writes `throwableMessage(_:)`, in a string or outside one, nor an error's
///   text property (`failure.message`, `appError.errorDescription`) nor a reflection of it.
/// - No string reads Navia's own message through `failureMessage(of:)` or `naviaMessage(of:)`.
/// - `privacy: .public` goes only on a type name, a count, an enum's name or fixed text.
/// - `localizedDescription` is read only where the allowlist below says.
@Suite
struct LogPrivacyGuardTests {
  /// The folders the app's Swift sources live in, from the root of the repository.
  private static let roots = [
    "Packages/NyxKit/Sources", "Packages/NyxLogic/Sources", "Packages/NyxCore/Sources", "App",
    "NotificationService", "ShareExtension",
  ]

  /// A use the guard lets stand, and why. `count` is how many of it a file holds: a use that goes
  /// away or a second one that comes fails the guard, so the list never outlives what it excuses.
  private struct Allowance {
    let file: String
    let rule: LogPrivacyScanner.Finding.Rule
    let text: String
    let count: Int
    let reason: String
  }

  private static let allowances = [
    Allowance(
      file: "NyxDesignSystem/Biometrics/BiometricsDevice.swift", rule: .localizedDescription,
      text: "localizedDescription", count: 3,
      reason: "the system's own text of a biometric prompt, which the screen shows as Android's "
        + "`errString`; it names no identifier of ours"),
    Allowance(
      file: "NyxData/Directory/OrgDirectoryCache.swift", rule: .bareError,
      text: "error.description", count: 1,
      reason: "`DirectoryRejectedError`'s own fixed text, never what the document supplied"),
    Allowance(
      file: "NyxData/Directory/OrgDirectoryDataSource.swift", rule: .bareError,
      text: "error.description", count: 1,
      reason: "`DirectoryRejectedError`'s own fixed text, never what the document supplied"),
    Allowance(
      file: "NyxData/Qr/QrCodeGenerator.swift", rule: .bareError,
      text: "error.message", count: 1,
      reason: "the encoder's own fixed words, ZXing's, for a size or a length; never the content"),
    Allowance(
      file: "NyxAppCore/Container/UITestLaunch.swift", rule: .bareError,
      text: "error.description", count: 1,
      reason: "`DirectoryRejectedError`'s own fixed text, in a build that only UI tests launch"),
    Allowance(
      file: "NyxProtocol/Directory/SignedDirectoryVerifier.swift", rule: .bareError,
      text: "error.description", count: 1,
      reason: "`JsonCanonicalizationError`'s own fixed text, inside `DirectoryRejectedError`'s"),
    Allowance(
      file: "NyxAttachments/Transfer/ItemDownloader.swift", rule: .bareError,
      text: "failure", count: 2,
      reason: "`BlobControlFailure`, an enum of fixed cases that carries no text"),
    Allowance(
      file: "NyxAttachments/Transfer/ItemUploader.swift", rule: .bareError,
      text: "failure", count: 1,
      reason: "`BlobControlFailure`, an enum of fixed cases that carries no text"),
    Allowance(
      file: "NyxAttachments/HTTP/BlobHttpClient.swift", rule: .bareError,
      text: "failure", count: 2,
      reason: "`BlobHttpFailure`, an enum of fixed cases that carries no text"),
    Allowance(
      file: "NyxAttachments/Control/BlobControlResult.swift", rule: .bareError,
      text: "failure", count: 1,
      reason: "`BlobControlFailure`, an enum of fixed cases that carries no text"),
    Allowance(
      file: "NyxNetwork/Transport/Control/MediatorPorts.swift", rule: .bareError,
      text: "failure", count: 1,
      reason: "`MediatorUnpackFailure`, whose description is its case, never the message"),
  ]

  /// The repository's root, read through `#filePath`.
  private static let repositoryRoot = URL(filePath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()

  private struct Scan {
    var findings: [LogPrivacyScanner.Finding] = []
    var files = 0
    var logCalls = 0
  }

  private static func scanSources() throws -> Scan {
    var scan = Scan()
    let manager = FileManager.default
    for root in roots {
      let folder = repositoryRoot.appending(path: root, directoryHint: .isDirectory)
      guard let walker = manager.enumerator(atPath: folder.path(percentEncoded: false)) else {
        continue
      }
      for case let relative as String in walker where relative.hasSuffix(".swift") {
        if relative.contains(".build/") { continue }
        let text = try String(contentsOf: folder.appending(path: relative), encoding: .utf8)
        let result = LogPrivacyScanner.scan(text, file: "\(root)/\(relative)")
        scan.findings += result.findings
        scan.logCalls += result.logCalls
        scan.files += 1
      }
    }
    return scan
  }

  // MARK: The sources

  @Test(
    "no source logs an error's text, shows it, or reads a localizedDescription outside the list")
  func sourcesKeepErrorTextOut() throws {
    let scan = try Self.scanSources()

    // The scan read the app: a path that moved would otherwise leave it reading nothing
    #expect(scan.files > 300, "the scan read \(scan.files) files")
    #expect(scan.logCalls > 800, "the scan found \(scan.logCalls) log calls")

    var remaining = scan.findings
    for allowance in Self.allowances {
      let matching = remaining.filter {
        $0.file.hasSuffix(allowance.file) && $0.rule == allowance.rule && $0.text == allowance.text
      }
      #expect(
        matching.count == allowance.count,
        "\(allowance.file) holds \(matching.count) of \(allowance.text), not \(allowance.count)")
      remaining.removeAll { finding in matching.contains(finding) }
    }
    #expect(remaining.isEmpty, "\(remaining.map(\.description).joined(separator: "\n"))")
  }

  @Test("each use the list lets stand says why")
  func allowancesGiveReasons() {
    #expect(Self.allowances.allSatisfy { !$0.reason.isEmpty && $0.count > 0 })
  }

  // MARK: The scanner

  private func rules(_ source: String) -> [LogPrivacyScanner.Finding.Rule] {
    LogPrivacyScanner.scan(source, file: "Snippet.swift").findings.map(\.rule)
  }

  @Test("it flags what puts an error's text in a log or a string")
  func flagsErrorText() {
    #expect(rules(#"log.warning("Failed: \(error)")"#) == [.bareError])
    #expect(
      rules(#"log.warning("Failed: \(error.localizedDescription)")"#) == [
        .bareError, .localizedDescription,
      ])
    #expect(rules(#"log.warning("Failed: \(error.description)")"#) == [.bareError])
    #expect(rules(#"self.log.error("Failed: \(failure.message)")"#) == [.bareError])
    // A fallback after it, and parentheses around it, do not hide it
    #expect(rules(#"banner = "Failed: \(self.error?.message ?? "")""#) == [.bareError])
    #expect(
      rules(#"log.error("Failed: \(result.failure?.message ?? "null")")"#) == [.bareError])
    #expect(rules(#"log.error("Failed: \((error))")"#) == [.bareError])
    #expect(rules(#"log.error("Failed: \((error?.message) ?? "null")")"#) == [.bareError])
    // A name outside the short list, and what else of an error holds its text
    #expect(rules(#"log.error("Failed: \(appError.message)")"#) == [.bareError])
    #expect(rules(#"log.error("Failed: \(navia.message)")"#) == [.bareError])
    #expect(rules(#"log.error("Failed: \(didCommError.description)")"#) == [.bareError])
    #expect(rules(#"log.error("Failed: \(error.errorDescription ?? "")")"#) == [.bareError])
    #expect(rules(#"log.error("Failed: \(error.failureReason ?? "")")"#) == [.bareError])
    #expect(rules(#"log.error("Failed: \(error as NSError)")"#) == [.bareError])
    #expect(rules(#"log.error("Failed: \((error as NSError))")"#) == [.bareError])
    #expect(rules(#"banner = "Failed: \(error?.message)""#) == [.bareError])
    #expect(rules(#"log.warning("Failed: \(String(describing: error))")"#) == [.reflectedError])
    #expect(
      rules(#"log.warning("Failed: \(String(reflecting: result.failure))")"#) == [.reflectedError])
    #expect(rules(#"log.error("Failed", error: error)"#) == [.errorArgument])
    #expect(rules(#"NyxLog(.app).error("Failed", error: cause)"#) == [.errorArgument])
    #expect(rules("log.error(\n  \"Failed\",\n  error: cause)") == [.errorArgument])
    #expect(
      rules(#"Self.log.warning("Failed: \(throwableMessage(error) ?? "null")")"#) == [
        .thrownMessage
      ])
    #expect(rules(#"log.verbose("x", error: error)"#) == [.errorArgument])
    #expect(rules(#"let text = error.localizedDescription"#) == [.localizedDescription])
    #expect(rules(##"log.debug(#"Failed: \#(error)"#)"##) == [.bareError])
    #expect(rules(#"log.debug("Failed: \(flag ? "a" : "\(error)")")"#) == [.bareError])
    // A string nested in an interpolation, and a call in the string around it
    #expect(rules(#"log.debug("\(wrap("(") + "\(cause)")")"#) == [.bareError])
  }

  @Test("it flags an error's text in a log call's arguments outside a string")
  func flagsErrorTextInArguments() {
    #expect(rules(#"log.error(throwableMessage(error) ?? "x")"#) == [.thrownMessage])
    #expect(rules(#"log.error("Pack failed: " + failure.message)"#) == [.bareError])
    #expect(rules(#"log.error(failure.message)"#) == [.bareError])
    #expect(rules(#"log.warning(appError.errorDescription ?? "x")"#) == [.bareError])
    #expect(rules(#"log.error(String(describing: error))"#) == [.reflectedError])
    #expect(
      rules(#"log.error("Failed " + String(reflecting: result.failure))"#) == [.reflectedError])
    #expect(rules(#"log.error(naviaMessage(of: error) ?? "x")"#) == [.naviaMessage])
    #expect(rules(#"log.verbose("x " + error.message)"#) == [.bareError])
    #expect(rules(#"log.info("x " + String(describing: type(of: error)))"#).isEmpty)
    #expect(rules(#"log.info(errorTypeName(error))"#).isEmpty)
    // Outside a log call it is a banner or a result, which the interpolation rules read
    #expect(rules(#"let text = "Failed: " + failure.message"#).isEmpty)
    // Counted once where it sits in a string
    #expect(
      rules(#"log.error("Failed: \(throwableMessage(error) ?? "null")")"#) == [.thrownMessage])
  }

  @Test("it flags Navia's own message read through its accessors, in a log or a string")
  func flagsNaviaMessage() {
    #expect(
      rules(#"log.warning("Failed: \(NaviaManager.failureMessage(of: error) ?? "null")")"#) == [
        .naviaMessage
      ])
    #expect(
      rules(
        #"return .generalError(message: "Store failed: \(failureMessage(of: error) ?? "null")")"#)
        == [.naviaMessage])
    #expect(rules(#"banner = "Failed: \(naviaMessage(of: error))""#) == [.naviaMessage])
    #expect(
      rules(#"log.error(NaviaManager.failureMessage(of: error) ?? "x")"#) == [.naviaMessage])
    // Kotlin's message of a domain error is what the use cases return, not a log's
    #expect(
      rules(
        #"return .networkError(message: "Failed to connect: \(throwableMessage(error) ?? "null")")"#
      )
      .isEmpty)
  }

  @Test("it flags a public interpolation that is not a type name, a count, an enum or fixed text")
  func flagsPublicPrivacy() {
    #expect(rules(#"log.debug("Peer \(did, privacy: .public)")"#) == [.publicPrivacy])
    #expect(rules(#"log.debug("Peer \(name.value, privacy: .public)")"#) == [.publicPrivacy])
    #expect(
      rules(#"log.debug("Error \(error, privacy: .public)")"#) == [.bareError, .publicPrivacy])
  }

  @Test("it lets pass a type name, a count, an enum and fixed text, public or not")
  func passesSafeText() {
    #expect(rules(#"log.warning("Failed: \(errorTypeName(error))")"#).isEmpty)
    #expect(rules(#"log.warning("Failed: \(String(describing: type(of: error)))")"#).isEmpty)
    #expect(rules(#"log.warning("Failed: \(errorTypeName(error), privacy: .public)")"#).isEmpty)
    #expect(
      rules(#"log.warning("Failed: \(String(describing: type(of: error)), privacy: .public)")"#)
        .isEmpty)
    #expect(rules(#"log.debug("Sent \(items.count, privacy: .public)")"#).isEmpty)
    #expect(rules(#"log.debug("Step \(step.rawValue, privacy: .public)")"#).isEmpty)
    #expect(rules(#"log.debug("Peer \(did, privacy: .private(mask: .hash))")"#).isEmpty)
    #expect(rules(#"log.warning("Failed: \(error.caseName) \(errorType) \(error.code)")"#).isEmpty)
    #expect(
      rules(#"log.warning("Failed: \(result.failure.map(errorTypeName) ?? "null")")"#).isEmpty)
    #expect(rules(#"log.warning("Failed", extra: \(isError), showError: \(showError))"#).isEmpty)
    // Only a call's own labelled arguments are the `error:` argument
    #expect(rules(#"log.warning("Failed \(describe(error: errorType))")"#).isEmpty)
    #expect(rules(#"log.warning("Failed", values: [error: 1])"#).isEmpty)
    // A result's case, which is not a log call
    #expect(rules(#"return .error(message: "x", error: error)"#).isEmpty)
  }

  @Test("it reads past comments and string literals as Swift does")
  func readsSwift() {
    #expect(rules(#"// log.warning("Failed: \(error)")"#).isEmpty)
    #expect(rules(#"/// log.warning("Failed: \(error)") and error.localizedDescription"#).isEmpty)
    #expect(rules("/* log.error(\"\\(error)\") /* nested */ error.localizedDescription */").isEmpty)
    #expect(rules(##"let sample = "log.warning(\"x\", error: error)""##).isEmpty)
    #expect(rules(##"let sample = #"log.warning("x", error: error)"#"##).isEmpty)
    #expect(rules("let sample = \"\"\"\nlog.warning(\"x\", error: error)\n\"\"\"").isEmpty)
    // A comment marker inside a string is not a comment
    #expect(rules("log.warning(\"https://x \\(error)\")") == [.bareError])
    // Lines are counted through all of it
    let found = LogPrivacyScanner.scan(
      "// one\n/* two\nthree */\nlet s = \"\"\"\nfour\n\"\"\"\nlog.warning(\"\\(error)\")",
      file: "Snippet.swift"
    ).findings
    #expect(found.map(\.line) == [7])
  }

  @Test("it flags a diagnostic event that carries a string, and lets integers pass")
  func flagsTextInADiagEvent() {
    #expect(rules(#"Diag.event(.wsClose, (.close, 1006))"#).isEmpty)
    #expect(rules(#"Diag.event(.appStart)"#).isEmpty)
    #expect(rules(#"Diag.event(.wsClose, (.close, code))"#).isEmpty)
    #expect(rules(#"Diag.event(.naviaErr, (.op, "\(did)"))"#) == [.diagText])
    #expect(rules(#"Diag.event(.appStart); // Diag.event(.x, "a")"#).isEmpty)
    // A comment and a string that only name the call are not a call
    #expect(rules(##"let sample = "Diag.event(.x, \"a\")""##).isEmpty)
  }

  @Test("it counts the log calls it finds")
  func countsLogCalls() {
    let result = LogPrivacyScanner.scan(
      """
      log.debug("a")
      Self.log.info("b")
      inboundLog.warning("c")
      flowLog.error("d")
      NyxLog(.app).security("e")
      log.verbose("f")
      return .error(message: "not a log")
      // log.debug("a comment")
      """, file: "Snippet.swift")

    #expect(result.logCalls == 6)
  }
}
