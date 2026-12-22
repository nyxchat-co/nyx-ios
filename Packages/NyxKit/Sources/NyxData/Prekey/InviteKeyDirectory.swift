import Foundation
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxProtocol

/// The mediator's key directory for a pending QR or link invite: the inviter stores the ML-KEM key
/// of the code's DID, the scanner fetches it and checks it against the `kh` of the code. A key is
/// kept 26 hours and a fetch does not consume it.
public protocol InviteKeyDirectory: Sendable {
  /// Whether the open connection's session lists `prekey/1`.
  func listed() -> Bool

  /// Stores `kem` for `did`; see `PrekeyExchange.publish(did:kem:send:)`.
  ///
  /// - Throws: `CancellationError` only.
  func publish(did: String, kem: Data) async throws -> KeyResult<Void>

  /// The 1184-byte key stored for `did`; see `PrekeyExchange.fetch(did:send:)`.
  ///
  /// - Throws: `CancellationError` only.
  func fetch(did: String) async throws -> KeyResult<Data>

  /// `fetch(did:)` asked by our DID `ourDid`: a mailbox asks on its own socket.
  func fetch(did: String, as ourDid: String) async throws -> KeyResult<Data>
}

extension InviteKeyDirectory {
  public func fetch(did: String, as ourDid: String) async throws -> KeyResult<Data> {
    try await fetch(did: did)
  }
}

/// `InviteKeyDirectory` over the control client; it sends nothing on a connection whose session
/// lacks `prekey/1`. The frames, their strict reading and the one retry after a timeout are
/// `PrekeyExchange`'s.
public struct MediatorInviteKeys: InviteKeyDirectory {
  private let controlClient: MediatorControlClient

  public init(controlClient: MediatorControlClient) {
    self.controlClient = controlClient
  }

  public func listed() -> Bool { controlClient.lists(.prekey) }

  public func publish(did: String, kem: Data) async throws -> KeyResult<Void> {
    try await PrekeyExchange.publish(did: did, kem: kem, send: send)
  }

  public func fetch(did: String) async throws -> KeyResult<Data> {
    try await PrekeyExchange.fetch(did: did, send: send)
  }

  /// A fresh request id per call: the control client mints one when it is given none.
  private var send: PrekeyExchange.Send {
    { [controlClient] type, members in
      try await controlClient.request(type, requires: [.prekey], members: members)
    }
  }
}

/// `InviteKeyDirectory` that sends a mailbox's own requests on that mailbox's socket and every
/// other on the main connection. A mailbox DID never reaches the main socket, so an invite or a
/// scan with the mode on stores and fetches the key from the mailbox it is for.
public struct RoutedInviteKeys: InviteKeyDirectory {
  private let main: any InviteKeyDirectory
  private let channel: any WhistleControl
  private let isMailbox: @Sendable (String) async -> Bool
  private let anonymityOn: @Sendable () -> Bool

  /// With `anonymityOn`, every key of a new invite is stored and fetched on a mailbox's own link, so
  /// whether `prekey/1` is listed is not the main socket's to say: it may not be up at all. A link
  /// whose mediator lacks the feature answers `featureNotListed`, which the mailbox's bring-up
  /// reports as the key being permanently unavailable.
  public init(
    main: any InviteKeyDirectory, channel: any WhistleControl,
    isMailbox: @escaping @Sendable (String) async -> Bool,
    anonymityOn: @escaping @Sendable () -> Bool = { false }
  ) {
    self.main = main
    self.channel = channel
    self.isMailbox = isMailbox
    self.anonymityOn = anonymityOn
  }

  public func listed() -> Bool { anonymityOn() || main.listed() }

  public func publish(did: String, kem: Data) async throws -> KeyResult<Void> {
    guard await isMailbox(did) else { return try await main.publish(did: did, kem: kem) }
    return try await PrekeyExchange.publish(did: did, kem: kem, send: send(from: did))
  }

  public func fetch(did: String) async throws -> KeyResult<Data> {
    try await main.fetch(did: did)
  }

  public func fetch(did: String, as ourDid: String) async throws -> KeyResult<Data> {
    guard await isMailbox(ourDid) else { return try await main.fetch(did: did) }
    return try await PrekeyExchange.fetch(did: did, send: send(from: ourDid))
  }

  private func send(from mailboxDid: String) -> PrekeyExchange.Send {
    { [channel] type, members in
      try await channel.request(
        whistleDid: mailboxDid, type: type, requires: [.prekey], members: members,
        timeout: AppConstants.Whistle.closeWaitForLink
      ).result
    }
  }
}
