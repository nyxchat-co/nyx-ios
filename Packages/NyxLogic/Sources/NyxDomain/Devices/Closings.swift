import Foundation

/// The closing of a DID (navia's `docs/protocol.md`, 5.15): its own signed statement that it is
/// closed for ever. A linked device signs one for every DID it has and gives it to the main device,
/// which presents them to the mediator when it removes the device.
public protocol Closer: Sendable {
  /// The closing of `did`, a DID of ours, signed with its key; nil when it could not be made.
  /// Throws while the store is closed.
  func sign(_ did: String) async throws -> Data?

  /// The DID that `closing` closes; nil when it is no closing or its signature does not verify.
  /// Throws while the store is closed.
  func owner(of closing: Data) async throws -> String?
}

/// What the mediator answers the AUTH of a closed DID with: its closing (protocol 5.2).
public protocol ClosedRefusal: Sendable {
  /// The mediator refused the AUTH of `did`, which this device had just sent, with `closing`.
  func take(did: String, closing: Data) async
}

/// A refusal nothing is done about.
public struct NoClosedRefusal: ClosedRefusal {
  public init() {}

  public func take(did: String, closing: Data) async {}
}

/// What the mediator did with one closing.
public enum CloseResult: Sendable, Equatable {
  case ok
  case invalid
  case later
}

/// What one `did-close` frame came to.
public enum CloseAnswer: Sendable, Equatable {
  /// One result for each closing of the frame, in order.
  case answered([CloseResult], retryAfterSeconds: Int64?)
  case rateLimited(retryAfterSeconds: Int64?)
  case unavailable(retryAfterSeconds: Int64?)
  /// Nothing is known to have been done: no connection, no `close/1` or no answer.
  case notTaken
}

/// The mediator's `did-close`.
public protocol DidCloser: Sendable {
  /// Presents `closings` on the link of `mailbox`, or on the main connection when it is nil.
  func close(_ closings: [Data], mailbox: String?) async throws -> CloseAnswer
}
