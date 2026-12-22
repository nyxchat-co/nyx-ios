import Foundation
import Testing

@testable import NyxFoundation

/// `NameOnlyError`, the error whose text no log line may carry: `LogSanitizer.describeError(_:)`
/// writes its `failureName` and nothing else, whatever the error says of itself.
struct NameOnlyErrorTests {
  private struct Quoting: NameOnlyError, CustomStringConvertible, LocalizedError {
    var failureName: String { "QuotingFailure" }
    var description: String { "no key for did:peer:2.Ez6LSquoted" }
    var errorDescription: String? { "no key for did:peer:2.Ez6LSquoted" }
  }

  @Test("describeError writes the name alone, though the error's own text quotes a DID")
  func describesByNameOnly() {
    #expect(LogSanitizer.describeError(Quoting()) == "QuotingFailure")
  }

  @Test("a line that folds the error in carries its name and none of its text")
  func foldedLineHoldsNoText() {
    let sink = RecordingSink()
    let log = NyxLog(.app, sink: sink, debugLevelsEnabled: true)

    log.warning("Open failed", error: Quoting())

    #expect(sink.entries.map(\.message) == ["Open failed — QuotingFailure"])
  }
}
