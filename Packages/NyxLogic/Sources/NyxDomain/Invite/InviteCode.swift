import Foundation
import NyxFoundation
import NyxProtocol

/// A one-time word code just made: the nonce of its invite and the eight words to show. The words
/// never reach a log.
public struct InviteCode: Sendable, CustomStringConvertible {
  public let nonce: String
  public let words: [String]

  public init(nonce: String, words: [String]) {
    self.nonce = nonce
    self.words = words
  }

  public var description: String { "InviteCode" }
}

/// What entering a one-time code came to at the mediator.
public enum CodeTake: Sendable {
  /// The invite the code carried: its DID and nonce, its keys and its ML-KEM key, which already
  /// hashes to the keys' `kh`.
  case taken(did: String, nonce: String, keys: InviteKeys, kem: Data)

  /// The code is not valid or was used: expired, taken by someone else, dropped, or a slot that
  /// does not commit to the code. All the same to the person.
  case invalid

  /// Over the mediator's limit; the same code may be tried after `retryAfterSeconds`, when it said.
  case rateLimited(retryAfterSeconds: Int64?)

  /// The mediator could not be reached or does not serve slots; nothing says the code is bad.
  case unavailable
}

/// What making a one-time code came to.
public enum CodeMade: Sendable {
  case made(InviteCode)

  /// The account holds as many live codes as the mediator allows and none can be revoked, so a
  /// new one has to wait for the oldest to lapse.
  case limitReached

  case failed
}

/// Makes the one-time word code shown beside the QR code, as an invite of its own
/// (`docs/protocols/word-codes.md`).
public struct CreateInviteCodeUseCase: Sendable {
  private let inviteRepository: any InviteRepository
  private let relay: (any CodeRelay)?

  public init(inviteRepository: any InviteRepository, relay: (any CodeRelay)? = nil) {
    self.inviteRepository = inviteRepository
    self.relay = relay
  }

  public func callAsFunction() async -> CodeMade {
    // A one-time code is a root of its own, and a linked device makes none
    if let relay, await relay.isLinked() { return .failed }
    return switch await inviteRepository.createInviteCode() {
    case .success(let code): .made(code)
    case .error(let error): error.cause is InviteCodeLimitError ? .limitReached : .failed
    case .loading: .failed
    }
  }
}

/// Ends the code shown last when the codes are refreshed: its slot is dropped and its DID closed.
public struct RevokeInviteCodeUseCase: Sendable {
  private let inviteRepository: any InviteRepository

  public init(inviteRepository: any InviteRepository) {
    self.inviteRepository = inviteRepository
  }

  @discardableResult
  public func callAsFunction() async -> Bool {
    await inviteRepository.revokeShownInviteCode()
  }
}

/// Takes the invite a one-time code names, from our own fresh DID `via`, with `claim`. Nothing is
/// sent to the code's owner here; the caller sends the INVITE when this answers `.taken`.
///
/// A code that is not valid or is rate limited discards `via`: a DID nobody will use must not stay
/// advertised, nor a mailbox open. `.unavailable` keeps it, with the claim, for the retry; the
/// caller withdraws it with `withdraw(_:)` when it gives the attempt up.
public struct TakeInviteCodeUseCase: Sendable {
  private static let claimBytes = 16

  private let inviteRepository: any InviteRepository

  public init(inviteRepository: any InviteRepository) {
    self.inviteRepository = inviteRepository
  }

  /// A fresh claim for the attempts at one code.
  public static func newClaim() -> Data {
    var generator = SystemRandomNumberGenerator()
    return Data((0..<claimBytes).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
  }

  public func callAsFunction(code: Data, via: String, claim: Data) async -> CodeTake {
    let taken = await inviteRepository.takeInviteCode(code, via: via, claim: claim)
    switch taken {
    case .taken, .unavailable: break
    case .invalid, .rateLimited: await inviteRepository.withdrawInviteDid(via)
    }
    return taken
  }

  public func withdraw(_ did: String) async {
    await inviteRepository.withdrawInviteDid(did)
  }
}
