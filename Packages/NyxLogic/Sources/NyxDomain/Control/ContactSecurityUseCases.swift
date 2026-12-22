import NyxProtocol

/// What the contact screen shows about the security of a direct chat: nyx-android's
/// `GetContactSecurityUseCase`.
public struct GetContactSecurityUseCase: Sendable {
  private let verification: any ContactVerificationRepository

  public init(verification: any ContactVerificationRepository) {
    self.verification = verification
  }

  /// The security of the direct chat `conversationId`, or nil for any other chat.
  public func callAsFunction(_ conversationId: String) async throws -> ContactSecurity? {
    try await verification.securityOf(conversationId: conversationId)
  }
}

/// The user compared the security code with the contact's and they match: the chat is verified, by
/// `VerifiedVia.digits`.
public struct ConfirmDigitsMatchUseCase: Sendable {
  private let verification: any ContactVerificationRepository

  public init(verification: any ContactVerificationRepository) {
    self.verification = verification
  }

  @discardableResult
  public func callAsFunction(_ conversationId: String) async throws -> Bool {
    try await verification.markVerified(conversationId: conversationId, via: .digits)
  }
}

/// The verification link `text` an app opened from outside Nyx: which chat it names, if any. Text
/// that is not a verification link, and a link that names no chat of this device, are
/// `LinkMatch.none`.
public struct ResolveVerifyLinkUseCase: Sendable {
  private let verification: any ContactVerificationRepository

  public init(verification: any ContactVerificationRepository) {
    self.verification = verification
  }

  public func callAsFunction(_ text: String) async throws -> LinkMatch {
    guard let link = VerifyLinkCodec.decode(text) else { return .none }
    return try await verification.resolveLink(link)
  }
}

/// The user confirmed the sheet of a verification link that named `conversationId`: it is verified,
/// by `VerifiedVia.link`.
public struct ConfirmVerifyLinkUseCase: Sendable {
  private let verification: any ContactVerificationRepository

  public init(verification: any ContactVerificationRepository) {
    self.verification = verification
  }

  @discardableResult
  public func callAsFunction(_ conversationId: String) async throws -> Bool {
    try await verification.markVerified(conversationId: conversationId, via: .link)
  }
}

/// The user cleared the verification of the chat `conversationId`; the contact is told nothing.
public struct ClearContactVerificationUseCase: Sendable {
  private let verification: any ContactVerificationRepository

  public init(verification: any ContactVerificationRepository) {
    self.verification = verification
  }

  @discardableResult
  public func callAsFunction(_ conversationId: String) async throws -> Bool {
    try await verification.clearVerification(conversationId: conversationId)
  }
}
