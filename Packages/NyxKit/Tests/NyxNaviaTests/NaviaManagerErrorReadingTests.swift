import Foundation
@preconcurrency import Navia
import NyxDomain
import NyxFoundation
import NyxTestSupport
import Testing

@testable import NyxNavia

/// `NaviaManager.isMissingEntry(_:)` and `failureMessage(of:)`: how a caller of the `IfOpen`
/// operations outside this module reads a missing entry and Kotlin's `e.message`, as nyx-android's
/// `InviteRepositoryImpl` reads a `DidCommException`.
struct NaviaManagerErrorReadingTests {
  @Test(
    "reads a DidCommError saying not found, in any case, as a missing entry",
    arguments: [
      DidCommError.DatabaseError(message: "Database error: Item not found"),
      .DatabaseError(message: "NOT FOUND"),
      .ParsingError(message: "not found"),
      .GeneralError(message: "Entry Not Found here"),
    ]
  )
  func missingEntry(error: DidCommError) {
    #expect(NaviaManager.isMissingEntry(error))
  }

  @Test("reads no other failure as a missing entry")
  func otherFailures() {
    #expect(!NaviaManager.isMissingEntry(DidCommError.DatabaseError(message: "store busy")))
    #expect(!NaviaManager.isMissingEntry(DidCommError.PackingError(message: "notfound")))
    // Not Navia's own error, whatever it says
    #expect(!NaviaManager.isMissingEntry(KotlinException("not found")))
    #expect(!NaviaManager.isMissingEntry(NaviaClosedError()))
  }

  @Test("gives a DidCommError's own message, and Kotlin's message of any other error")
  func failureMessages() {
    #expect(
      NaviaManager.failureMessage(of: DidCommError.DatabaseError(message: "Database error: busy"))
        == "Database error: busy")
    #expect(NaviaManager.failureMessage(of: NaviaClosedError()) == "Navia is closed")
    #expect(
      NaviaManager.failureMessage(of: AppError.databaseError(message: "store locked"))
        == "store locked")
    #expect(NaviaManager.failureMessage(of: MessagelessFailure()) == nil)
  }

  @Test(
    "a DidCommError is written by its case wherever a log line or a domain error names it",
    arguments: [
      (DidCommError.DatabaseError(message: Self.naviaText), "DatabaseError"),
      (.ParsingError(message: Self.naviaText), "ParsingError"),
      (.DidGenerationError(message: Self.naviaText), "DidGenerationError"),
      (.PackingError(message: Self.naviaText), "PackingError"),
      (.UnpackingError(message: Self.naviaText), "UnpackingError"),
      (.ValidationError(message: Self.naviaText), "ValidationError"),
      (.GeneralError(message: Self.naviaText), "GeneralError"),
    ]
  )
  func writtenByCase(error: DidCommError, name: String) {
    // The error's own text and its reflected description both quote the DID
    #expect(NaviaManager.failureMessage(of: error)?.contains("did:peer") == true)
    #expect(String(reflecting: error).contains("did:peer"))

    #expect(errorTypeName(error) == name)
    #expect(NaviaManager.failureName(of: error) == name)
    #expect(throwableMessage(error) == name)
    #expect(LogSanitizer.describeError(error) == name)
    // A general error made of it names it and does not hold it
    let appError = error.toAppError()
    #expect(appError.message == name)
    #expect(appError.cause == nil)
  }

  private static let naviaText = "askar has no key for did:peer:2.Ez6LSghwSEmVQKmpAAAA"
}
