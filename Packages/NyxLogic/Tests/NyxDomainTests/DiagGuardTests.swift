import Foundation
import Testing

/// What keeps the diagnostic log free of text: only `NyxData/Diag` builds a line with navia, only
/// the log's store touches the table, and `NyxLog` has no way into either. The strings an event
/// may not carry are checked by `LogPrivacyGuardTests` (`Diag.event(`).
@Suite
struct DiagGuardTests {
  private static let roots = [
    "Packages/NyxKit/Sources", "Packages/NyxLogic/Sources", "Packages/NyxCore/Sources", "App",
    "NotificationService", "ShareExtension",
  ]

  private static let repositoryRoot = URL(filePath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()

  /// The files under the roots whose text matches `pattern`, as paths from the repository's root.
  private static func files(matching pattern: Regex<Substring>) throws -> Set<String> {
    var found: Set<String> = []
    for root in roots {
      let folder = repositoryRoot.appending(path: root, directoryHint: .isDirectory)
      guard let walker = FileManager.default.enumerator(atPath: folder.path(percentEncoded: false))
      else { continue }
      for case let relative as String in walker where relative.hasSuffix(".swift") {
        if relative.contains(".build/") { continue }
        let text = try String(contentsOf: folder.appending(path: relative), encoding: .utf8)
        if text.contains(pattern) { found.insert("\(root)/\(relative)") }
      }
    }
    return found
  }

  @Test("only the log's folder builds, checks and seals event lines with navia")
  func onlyTheDiagFolderCallsNavia() throws {
    let callers = try Self.files(
      matching: #/\b(?:diagLine|diagCrashLine|diagLineValid|diagSeal)\(/#)

    #expect(
      callers == [
        "Packages/NyxKit/Sources/NyxData/Diag/DiagLog.swift"
      ], "\(callers.sorted())")
  }

  @Test("only the log's store writes the table")
  func onlyTheStoreTouchesTheTable() throws {
    let touching = try Self.files(matching: #/\bdiag_event\b/#)

    #expect(
      touching == [
        "Packages/NyxKit/Sources/NyxPersistence/Stores/DiagEventStore.swift",
        "Packages/NyxKit/Sources/NyxPersistence/Schema/AppDatabaseSchema.swift",
        "Packages/NyxKit/Sources/NyxBackup/ExportScope.swift",
      ], "\(touching.sorted())")
  }

  @Test("the logger of NyxFoundation does not reach the diagnostic log")
  func theLoggerHasNoWayIn() throws {
    let reaching = try Self.files(matching: #/\bDiag(?:Log|\.event)\b/#).filter {
      $0.hasPrefix("Packages/NyxCore/")
    }

    #expect(reaching.isEmpty, "\(reaching.sorted())")
  }

  @Test("only the diagnostics folder of the app core reads MetricKit")
  func onlyOneFileReadsMetricKit() throws {
    let readers = try Self.files(matching: #/\bimport MetricKit\b/#)

    #expect(readers == ["Packages/NyxKit/Sources/NyxAppCore/Diagnostics/MetricKitDiag.swift"])
  }
}
