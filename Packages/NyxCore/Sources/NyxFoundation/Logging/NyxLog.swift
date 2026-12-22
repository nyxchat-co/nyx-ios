import Foundation
import os

/// The app's logger for one area, the port of nyx-android's `Logger` and `TaggedLogger`.
///
/// ```swift
/// private let log = NyxLog(.websocket)
/// log.debug("Socket authenticated")
/// log.warning("Frame refused: \(errorTypeName(error))")
/// ```
///
/// Every line goes through `LogSanitizer.sanitize(_:)` before it is written, and an error passed
/// beside a line is folded into it as `LogSanitizer.describeError(_:)`, sanitized, in every build.
/// The app's own code does not pass one: it writes the error's type, as nyx-android logs
/// `javaClass.simpleName`, because an error's text can quote a DID, a key or a path that the
/// sanitizer does not know. `LogPrivacyGuardTests` fails on a log call with an `error:` argument.
/// The default sink writes to the unified log through `os.Logger`, under the subsystem
/// `com.nyx.nyxchat` and the area's category, with the whole line as one `.private` value: a log
/// read off the device (Console, a sysdiagnose) shows `<private>` in its place unless private data
/// logging is turned on for the device.
///
/// - `verbose`, `debug` and `info` write only in debug builds; a release build never evaluates
///   their message. Informational breadcrumbs are the most common accidental carrier of
///   identifiers ("connected as did:peer:…"), so they follow the same debug-only rule.
/// - `warning`, `error` and `security` write in every build, because a failure needs a trace.
/// - `performance` and `measure` write only in debug builds.
///
/// This is a safety net, not a licence to log secrets: keep sensitive values out of the message
/// in the first place.
public struct NyxLog: Sendable {
  /// The unified log subsystem of every line the app and its extension write.
  public static let subsystem = "com.nyx.nyxchat"

  /// Whether this module was compiled for a debug build.
  public static var isDebugBuild: Bool {
    #if DEBUG
      true
    #else
      false
    #endif
  }

  /// The area this logger writes for.
  public let category: Category

  private let sink: any LogSink
  private let debugLevelsEnabled: Bool

  /// A logger for `category` that writes to the unified log, with the debug levels on in debug
  /// builds only.
  public init(_ category: Category) {
    self.init(category, sink: OSLogSink(), debugLevelsEnabled: Self.isDebugBuild)
  }

  /// A logger for `category` that writes to `sink`, for tests: `debugLevelsEnabled` false writes
  /// what a release build writes.
  public init(_ category: Category, sink: any LogSink, debugLevelsEnabled: Bool = isDebugBuild) {
    self.category = category
    self.sink = sink
    self.debugLevelsEnabled = debugLevelsEnabled
  }

  /// Logs a verbose line, in debug builds only.
  public func verbose(_ message: @autoclosure () -> String, error: (any Error)? = nil) {
    guard debugLevelsEnabled else { return }
    sink.write(.verbose, category: category.name, message: line(message(), error))
  }

  /// Logs a debug line, in debug builds only.
  public func debug(_ message: @autoclosure () -> String, error: (any Error)? = nil) {
    guard debugLevelsEnabled else { return }
    sink.write(.debug, category: category.name, message: line(message(), error))
  }

  /// Logs an informational line, in debug builds only. Anything needed in a release build
  /// belongs in `warning`, `error` or `security`.
  public func info(_ message: @autoclosure () -> String, error: (any Error)? = nil) {
    guard debugLevelsEnabled else { return }
    sink.write(.info, category: category.name, message: line(message(), error))
  }

  /// Logs a warning, in every build.
  public func warning(_ message: @autoclosure () -> String, error: (any Error)? = nil) {
    sink.write(.warning, category: category.name, message: line(message(), error))
  }

  /// Logs an error, in every build.
  public func error(_ message: @autoclosure () -> String, error: (any Error)? = nil) {
    sink.write(.error, category: category.name, message: line(message(), error))
  }

  /// Logs a security event at the warning level, in every build, under the category
  /// `SECURITY_<category>`, as Android tags it `SECURITY_<tag>`.
  public func security(_ message: @autoclosure () -> String) {
    sink.write(
      .warning,
      category: "SECURITY_\(category.name)",
      message: LogSanitizer.sanitize(message())
    )
  }

  /// Logs `"<operation> took <n>ms"` at the debug level under the category `PERF_<category>`, in
  /// debug builds only.
  public func performance(_ operation: @autoclosure () -> String, duration: Duration) {
    guard debugLevelsEnabled else { return }
    sink.write(
      .debug,
      category: "PERF_\(category.name)",
      message: LogSanitizer.sanitize("\(operation()) took \(duration.wholeMilliseconds)ms")
    )
  }

  /// Runs `body` and, in debug builds, logs how long it took with `performance(_:duration:)`.
  public func measure<T>(_ operation: String, _ body: () throws -> T) rethrows -> T {
    guard debugLevelsEnabled else { return try body() }
    let start = ContinuousClock.now
    let result = try body()
    performance(operation, duration: ContinuousClock.now - start)
    return result
  }

  /// Runs `body` on the caller's actor and, in debug builds, logs how long it took with
  /// `performance(_:duration:)`.
  public func measure<T>(
    _ operation: String,
    isolation: isolated (any Actor)? = #isolation,
    _ body: () async throws -> T
  ) async rethrows -> T {
    guard debugLevelsEnabled else { return try await body() }
    let start = ContinuousClock.now
    let result = try await body()
    performance(operation, duration: ContinuousClock.now - start)
    return result
  }

  /// `message` sanitized, with `error` described after it when there is one.
  private func line(_ message: String, _ error: (any Error)?) -> String {
    let sanitized = LogSanitizer.sanitize(message)
    guard let error else { return sanitized }
    return "\(sanitized) — \(LogSanitizer.describeError(error))"
  }
}

extension NyxLog {
  /// The level of a line, from the least to the most severe.
  public enum Level: Int, CaseIterable, Comparable, Sendable {
    case verbose
    case debug
    case info
    case warning
    case error

    public static func < (lhs: Level, rhs: Level) -> Bool { lhs.rawValue < rhs.rawValue }

    /// The unified log type a line of this level is written at. The unified log has no verbose
    /// level, and `os.Logger.warning` writes an error, so a warning is written at the default
    /// level, which the unified log stores as it stores errors, and the two stay apart.
    var osLogType: OSLogType {
      switch self {
      case .verbose, .debug: .debug
      case .info: .info
      case .warning: .default
      case .error: .error
      }
    }
  }

  /// The area of the app a line comes from, its unified log category. A module may add its own
  /// in an extension.
  public struct Category: Hashable, Sendable {
    /// The category's name in the unified log.
    public let name: String

    /// A category named `name`.
    public init(_ name: String) {
      self.name = name
    }

    /// The composition root, the app's lifecycle and its extension's.
    public static let app = Category("app")
    /// Keys, the Keychain, the PIN and biometrics.
    public static let keys = Category("keys")
    /// The app lock.
    public static let lock = Category("lock")
    /// The encrypted database.
    public static let persistence = Category("persistence")
    /// Navia, the DIDComm library.
    public static let navia = Category("navia")
    /// HTTP and certificate pinning.
    public static let network = Category("network")
    /// The mediator socket and its control requests.
    public static let websocket = Category("websocket")
    /// Push registration and the notification service extension.
    public static let push = Category("push")
    /// Attachments: picking, preparing, transfer and viewing.
    public static let attachments = Category("attachments")
    /// Conversations and messages.
    public static let chat = Category("chat")
    /// Contacts and invitations.
    public static let contacts = Category("contacts")
    /// Group chats.
    public static let groups = Category("groups")
    /// Whistles and the organisation directory.
    public static let whistles = Category("whistles")
    /// Onboarding.
    public static let onboarding = Category("onboarding")
    /// Settings.
    public static let settings = Category("settings")
    /// Strings and the in-app language.
    public static let l10n = Category("l10n")
    /// The payment tokens: the wallet, the issuer and the funding of marks.
    public static let pay = Category("pay")
  }
}

/// Where `NyxLog` writes its lines, already sanitized.
public protocol LogSink: Sendable {
  /// Writes `message`, sanitized, at `level` under `category`.
  func write(_ level: NyxLog.Level, category: String, message: String)
}

/// The unified log, through `os.Logger`: the subsystem `com.nyx.nyxchat`, the line's category, and
/// the line as one `.private` value. A release build writes every line under one neutral category:
/// the category names are public, and a sysdiagnose would show which features ran, and when.
struct OSLogSink: LogSink {
  static let releaseCategory = "app"

  static func osCategory(_ category: String, debugBuild: Bool) -> String {
    debugBuild ? category : releaseCategory
  }

  func write(_ level: NyxLog.Level, category: String, message: String) {
    Logger(
      subsystem: NyxLog.subsystem,
      category: Self.osCategory(category, debugBuild: NyxLog.isDebugBuild)
    )
    .log(level: level.osLogType, "\(message, privacy: .private)")
  }
}
