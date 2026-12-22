import Foundation
import NyxFoundation
import Testing

@testable import NyxDomain

/// The port of nyx-android's `ErrorHandlerTest`: what an error becomes before a banner, a state or
/// a log line can carry it. Android's `InternalException` (Navia's Rust panic) is, on iOS, the
/// failure `NaviaBinding` names by its type (`NameOnlyError`; `NaviaBindingFailureTests` runs a
/// panic through the binding itself), and the plain unexpected error is `KotlinException`.
struct ErrorHandlerTests {
  /// What the bindings hand up for a panic once `NaviaBinding` has named it: the type's name, and
  /// a description that quotes the panic's text, as Rust's does.
  private struct PanicName: NameOnlyError, CustomStringConvertible, CustomDebugStringConvertible {
    let failureName = "InternalException"
    let panic = "panicked at did:peer:2.EzSecretDid, /data/user/0/com.nyx.nyxchat/files/navia.db"
    var description: String { panic }
    var debugDescription: String { panic }
  }

  @Test("should name a Rust panic by its type and carry none of its text")
  func namesAPanicByItsType() {
    let error = PanicName().toAppError()

    guard case .unknownError(let message, let cause) = error else {
      Issue.record("expected an unknown error, got \(error)")
      return
    }
    #expect(message == "InternalException")
    #expect(cause == nil, "the panic is not kept as the cause either")
  }

  @Test("should print no text of a Rust panic")
  func printsNoTextOfAPanic() {
    let error = PanicName().toAppError()

    for text in [String(describing: error), "\(error)", String(reflecting: error)] {
      #expect(!text.contains("did:peer"))
      #expect(!text.contains("navia.db"))
    }
  }

  @Test("should keep the message of an ordinary unexpected error")
  func keepsTheMessageOfAnOrdinaryError() {
    let error = KotlinException("a state").toAppError()

    guard case .unknownError(let message, let cause) = error else {
      Issue.record("expected an unknown error, got \(error)")
      return
    }
    #expect(message == "a state")
    #expect(cause as? KotlinException == KotlinException("a state"))
  }
}
