import NyxFoundation
import Testing

@testable import NyxDomain

/// `GroupFailure` and the name-only errors `errorTypeName(_:)` and `throwableMessage(_:)` read:
/// nyx-android's `GroupFailure` classes and its `javaClass.simpleName`, which a log line writes
/// where it would write the message.
struct GroupFailureTests {
  private static let named: [(GroupFailure, String)] = [
    (.notGroupMember, "NotGroupMember"),
    (.senderNotGroupMember, "SenderNotGroupMember"),
    (.notActiveGroup, "NotActiveGroup"),
    (.memberNotRemovable, "MemberNotRemovable"),
    (.noDirectChat, "NoDirectChat"),
    (.rejoinRefused, "RejoinRefused"),
    (.inviteNotFound, "InviteNotFound"),
    (.inviteNotPending, "InviteNotPending"),
    (.inviteCancelledByLeave, "InviteCancelledByLeave"),
    (.accepterDidInUse, "AccepterDidInUse"),
    (.inviterDidInUse, "InviterDidInUse"),
    (.inviteKeysRefused, "InviteKeysRefused"),
    (.socketNotConnected, "SocketNotConnected"),
    (.socketRefused, "SocketRefused"),
    (.resendTooSoon, "ResendTooSoon"),
    (.invitePackFailed(errorType: "PackingError"), "InvitePackFailed"),
    (.acceptPackFailed(errorType: "PackingError"), "AcceptPackFailed"),
    (.unexpectedResult, "UnexpectedResult"),
  ]

  @Test("each failure is named as Android's class is, whether read bare or inside its AppError")
  func namesEachFailure() {
    for (failure, name) in Self.named {
      #expect(failure.name == name)
      #expect(errorTypeName(failure) == name)
      #expect(errorTypeName(failure.appError) == name)
      #expect(failure.appError.message == failure.message)
      #expect(failure.appError.kind == .generalError)
      #expect(failure.appError.cause as? GroupFailure == failure)
    }
    #expect(Set(Self.named.map(\.1)).count == Self.named.count)
  }

  @Test("a pack failure names the type of Navia's error and nothing else of it")
  func packFailuresKeepOnlyTheType() {
    #expect(
      GroupFailure.invitePackFailed(errorType: "PackingError").message
        == "Failed to send invite: PackingError")
    #expect(
      GroupFailure.acceptPackFailed(errorType: "PackingError").message
        == "Failed to send accept: PackingError")
  }

  @Test("an error with no group failure is named by its kind, then by its type")
  func otherErrorsKeepTheirNames() {
    #expect(
      errorTypeName(AppError.databaseError(message: "no key for did:peer:2.Ez")) == "DatabaseError")
    #expect(
      errorTypeName(AppError.generalError(message: "x", cause: SomeFailure())) == "GeneralError")
    #expect(errorTypeName(SomeFailure()) == "SomeFailure")
  }

  @Test("a name-only error is written by its name by every reader, and drops out of a domain error")
  func nameOnlyErrorReadsAsItsName() {
    let error = QuotingNameOnlyError()

    #expect(errorTypeName(error) == "QuotingFailure")
    #expect(throwableMessage(error) == "QuotingFailure")
    #expect(LogSanitizer.describeError(error) == "QuotingFailure")
    let appError = error.toAppError()
    #expect(appError.message == "QuotingFailure")
    #expect(appError.cause == nil)
    #expect(!appError.message.contains("did:"))
  }

  private struct SomeFailure: Error {}

  private struct QuotingNameOnlyError: NameOnlyError, CustomStringConvertible {
    var failureName: String { "QuotingFailure" }
    var description: String { "no key for did:peer:2.Ez6LSquoted" }
  }
}
