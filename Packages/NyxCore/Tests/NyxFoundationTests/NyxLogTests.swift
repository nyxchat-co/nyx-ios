import Foundation
import OSLog
import Testing

@testable import NyxFoundation

/// `NyxLog`: which levels write in which build, where each line goes, and how it reaches the
/// unified log.
struct NyxLogTests {
  @Test("writes under the subsystem com.nyx.nyxchat")
  func subsystem() {
    #expect(NyxLog.subsystem == "com.nyx.nyxchat")
  }

  @Test("a release build writes every line under one neutral category")
  func releaseCategory() {
    #expect(OSLogSink.osCategory("whistles", debugBuild: false) == "app")
    #expect(OSLogSink.osCategory("SECURITY_pay", debugBuild: false) == "app")
    #expect(OSLogSink.osCategory("whistles", debugBuild: true) == "whistles")
  }

  @Test("the test build is a debug build, so the debug levels are on by default")
  func testBuildIsDebug() {
    // A failure here means DEBUG is not defined for this package in this build system, and the
    // debug-only levels would never write
    #expect(NyxLog.isDebugBuild)
  }

  @Test(
    "writes each level at its own level under the area's category, when the debug levels are on"
  )
  func writesEveryLevelInDebug() {
    let sink = RecordingSink()
    let log = NyxLog(.chat, sink: sink, debugLevelsEnabled: true)

    log.verbose("v")
    log.debug("d")
    log.info("i")
    log.warning("w")
    log.error("e")

    #expect(
      sink.entries == [
        .init(level: .verbose, category: "chat", message: "v"),
        .init(level: .debug, category: "chat", message: "d"),
        .init(level: .info, category: "chat", message: "i"),
        .init(level: .warning, category: "chat", message: "w"),
        .init(level: .error, category: "chat", message: "e"),
      ]
    )
  }

  @Test("writes only warnings, errors and security events when the debug levels are off")
  func writesOnlyReleaseLevelsInRelease() {
    let sink = RecordingSink()
    let log = NyxLog(.chat, sink: sink, debugLevelsEnabled: false)

    log.verbose("v")
    log.debug("d")
    log.info("i")
    log.performance("op", duration: .milliseconds(5))
    #expect(log.measure("op") { 7 } == 7)
    log.warning("w")
    log.error("e")
    log.security("s")

    #expect(
      sink.entries == [
        .init(level: .warning, category: "chat", message: "w"),
        .init(level: .error, category: "chat", message: "e"),
        .init(level: .warning, category: "SECURITY_chat", message: "s"),
      ]
    )
  }

  @Test("never builds the message of a level that is off")
  func doesNotEvaluateMessageOfLevelThatIsOff() {
    let log = NyxLog(.chat, sink: RecordingSink(), debugLevelsEnabled: false)
    let built = Counter()

    log.verbose(built.next())
    log.debug(built.next())
    log.info(built.next())
    log.performance(built.next(), duration: .zero)

    #expect(built.count == 0)
  }

  @Test("sanitizes every line, at every level")
  func sanitizesEveryLevel() {
    let sink = RecordingSink()
    let log = NyxLog(.chat, sink: sink, debugLevelsEnabled: true)
    let did = "did:peer:2.Ez6LSghwSEmVQKmpNXcgLwzPrsHvbNbxJKQNvg"

    log.verbose(did)
    log.debug(did)
    log.info(did)
    log.warning(did)
    log.error(did)
    log.security(did)
    log.performance(did, duration: .zero)

    #expect(sink.entries.count == 7)
    #expect(sink.entries.allSatisfy { $0.message.hasPrefix("did:peer:2.E…") })
  }

  @Test("folds an error into the line, described and sanitized, at every level")
  func foldsErrorIntoLine() {
    let sink = RecordingSink()
    let log = NyxLog(.chat, sink: sink, debugLevelsEnabled: true)
    let error = IllegalStateException("pack failed for did:peer:2.Ez6LSghwSEmVQKmp")
    let line = "send failed — IllegalStateException: pack failed for did:peer:2.E…"

    log.verbose("send failed", error: error)
    log.debug("send failed", error: error)
    log.info("send failed", error: error)
    log.warning("send failed", error: error)
    log.error("send failed", error: error)

    #expect(sink.entries.map(\.message) == Array(repeating: line, count: 5))
  }

  @Test("folds an error that writes no description into the line by its case, not its bytes")
  func foldsReflectedErrorByCase() {
    enum BlobCipherError: Error {
      case unwrapFailed(wrappedKey: [UInt8])
    }
    let sink = RecordingSink()
    let log = NyxLog(.attachments, sink: sink, debugLevelsEnabled: false)
    let error = BlobCipherError.unwrapFailed(wrappedKey: [UInt8](repeating: 7, count: 32))

    log.warning("unwrap failed", error: error)
    log.error("unwrap failed", error: error)

    #expect(
      sink.entries.map(\.message)
        == Array(repeating: "unwrap failed — BlobCipherError: unwrapFailed", count: 2)
    )
  }

  @Test("writes a security event at the warning level under SECURITY_<category>")
  func writesSecurityEvent() {
    let sink = RecordingSink()
    let log = NyxLog(.lock, sink: sink, debugLevelsEnabled: true)

    log.security("PIN lockout started, seed=00ff")

    #expect(
      sink.entries == [
        .init(
          level: .warning, category: "SECURITY_lock", message: "PIN lockout started, [REDACTED]")
      ]
    )
  }

  @Test(
    "writes a performance line as '<operation> took <n>ms' at the debug level under PERF_<category>"
  )
  func writesPerformanceLine() {
    let sink = RecordingSink()
    let log = NyxLog(.keys, sink: sink, debugLevelsEnabled: true)

    log.performance("verifyPin", duration: .milliseconds(1_234) + .microseconds(900))

    #expect(
      sink.entries == [
        .init(level: .debug, category: "PERF_keys", message: "verifyPin took 1234ms")
      ]
    )
  }

  @Test("measures a block, hands back its value and logs how long it took")
  func measuresBlock() throws {
    let sink = RecordingSink()
    let log = NyxLog(.keys, sink: sink, debugLevelsEnabled: true)

    #expect(log.measure("checkAppIntegrity") { 42 } == 42)
    #expect(throws: IllegalStateException.self) {
      try log.measure("verifyPin") { throw IllegalStateException("bad") }
    }

    let lines = sink.entries
    #expect(lines.count == 1)
    let line = try #require(lines.first)
    #expect(line.level == .debug)
    #expect(line.category == "PERF_keys")
    #expect(line.message.hasPrefix("checkAppIntegrity took "))
    #expect(line.message.hasSuffix("ms"))
  }

  @Test("measures an async block on the caller's actor")
  @MainActor
  func measuresAsyncBlock() async {
    let sink = RecordingSink()
    let log = NyxLog(.keys, sink: sink, debugLevelsEnabled: true)

    let value = await log.measure("verifyPin") {
      await Task.yield()
      MainActor.assertIsolated()
      return 7
    }

    #expect(value == 7)
    #expect(sink.entries.map(\.category) == ["PERF_keys"])
  }

  @Test("maps each level to its unified log type")
  func mapsLevelsToLogTypes() {
    #expect(NyxLog.Level.allCases.map(\.osLogType) == [.debug, .debug, .info, .default, .error])
    #expect(NyxLog.Level.allCases == NyxLog.Level.allCases.sorted())
  }

  @Test("names a category per area")
  func categoryNames() {
    let categories: [NyxLog.Category] = [
      .app, .keys, .lock, .persistence, .navia, .network, .websocket, .push, .attachments, .chat,
      .contacts, .groups, .whistles, .onboarding, .settings, .l10n,
    ]
    #expect(
      categories.map(\.name) == [
        "app", "keys", "lock", "persistence", "navia", "network", "websocket", "push",
        "attachments", "chat", "contacts", "groups", "whistles", "onboarding", "settings", "l10n",
      ]
    )
  }

  // Reading the unified log back takes OSLogStore, which scans the whole store, some ten
  // seconds, so this runs on macOS, under `swift test`, only.
  #if os(macOS)
    @Test("the default sink writes each line to the unified log as one private value")
    func writesToUnifiedLog() throws {
      let category = NyxLog.Category("test-\(UUID().uuidString)")
      let log = NyxLog(category)
      let store = try OSLogStore(scope: .currentProcessIdentifier)
      let start = store.position(date: Date().addingTimeInterval(-1))

      log.info("informed")
      log.warning("warned for did:peer:2.Ez6LSghwSEmVQKmpNXcg")
      log.error("failed")
      log.security("security event")

      let predicate = NSPredicate(
        format: "subsystem == %@ AND (category == %@ OR category == %@)",
        NyxLog.subsystem,
        category.name,
        "SECURITY_\(category.name)"
      )
      let entries = try store.getEntries(at: start, matching: predicate)
        .compactMap { $0 as? OSLogEntryLog }

      #expect(
        entries.map(\.category) == [
          category.name, category.name, category.name, "SECURITY_\(category.name)",
        ]
      )
      #expect(entries.map(\.level) == [.info, .notice, .error, .notice])
      for entry in entries {
        #expect(entry.formatString == "%{private}s")
        #expect(!entry.composedMessage.contains("Ez6LSghwSEmVQKmp"))
      }
    }
  #endif
}

/// Counts the messages a test built.
private final class Counter: Sendable {
  private let built = OSAllocatedUnfairLock(initialState: 0)

  var count: Int { built.withLock { $0 } }

  func next() -> String {
    built.withLock { count in
      count += 1
      return "message \(count)"
    }
  }
}
