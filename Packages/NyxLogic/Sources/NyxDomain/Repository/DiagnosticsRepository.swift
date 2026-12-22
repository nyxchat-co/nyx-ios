/// The diagnostic log and its one report. A report leaves the phone only through `send()`, which
/// the person starts with a button.
/// What the diagnostic log keeps.
public enum DiagnosticsLog {
  /// How many days of events the log keeps, so the longest span a report covers.
  public static let retentionDays = 7
}

public protocol DiagnosticsRepository: Sendable {
  /// The lines a report would carry now, oldest first. Empty while the app is locked.
  func lines() async -> [String]

  /// The code (`XXXXX-XXXXX`) of a report that was sealed and not yet sent, or nil.
  func pendingCode() -> String?

  /// Seals the log into a report, which empties the log, and returns its code. The report waits
  /// for `send()`.
  ///
  /// - Throws: when the app is locked or navia refuses the log.
  func seal() async throws -> String

  /// Sends the sealed report to the mediator over Tor, after a random wait of up to two minutes.
  /// A report that does not reach it stays sealed for the next call.
  ///
  /// - Throws: when no report is sealed, Tor does not carry the request or the mediator refuses it.
  func send() async throws

  /// Empties the log and drops a report that was sealed and not sent.
  func clear() async
}
