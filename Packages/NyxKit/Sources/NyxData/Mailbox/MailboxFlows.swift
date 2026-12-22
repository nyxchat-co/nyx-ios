import NyxDomain
import NyxProtocol

/// What the invite and group flows need to run with the maximum anonymity mode on: where a new
/// receive DID comes from, whether the mode is on, and the wire that writes a mailbox's frames on
/// that mailbox's own socket. A mailbox DID is never packed for the main socket.
public struct MailboxFlows: Sendable {
  public let receiveDids: any ReceiveDidFactory
  public let anonymity: any MaximumAnonymityRepository
  let wire: any WhistleWire

  public init(
    receiveDids: any ReceiveDidFactory, anonymity: any MaximumAnonymityRepository,
    wire: any WhistleWire
  ) {
    self.receiveDids = receiveDids
    self.anonymity = anonymity
    self.wire = wire
  }

  /// Whether `did` is a mailbox, whose frames go on its own link. A closed Navia cannot tell, and
  /// reads as no.
  public func usesOwnLink(_ did: String) async -> Bool {
    (try? await wire.carries(did)) ?? false
  }

  /// Writes `envelope` from `did` to `to` on `did`'s own socket when `did` is a mailbox, packing it
  /// in this call; nil for any other DID, which the caller sends as before.
  func send(_ envelope: String, from did: String, to: String, openNavia: Bool) async throws
    -> AckResult?
  {
    guard try await wire.carries(did) else { return nil }
    return try await wire.send(whistleDid: did, to: to, envelope: envelope, openNavia: openNavia)
  }
}
