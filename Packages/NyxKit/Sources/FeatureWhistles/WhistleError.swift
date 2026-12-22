import NyxFoundation
import NyxL10n

/// What went wrong, in the vocabulary the Whistles screens speak.
///
/// View models hold this rather than a resolved string, so the message re-resolves after a
/// language change. The raw value is the Kotlin name.
public enum WhistleError: String, Sendable, Hashable, CaseIterable {
  /// The mediator could not be reached, or answered with something unusable. Retryable.
  case directoryUnavailable = "DIRECTORY_UNAVAILABLE"

  /// A directory document arrived but did not verify. `docs/protocols/whistles.md`, "Signed
  /// directory" discards such a document whole, so this is a hard stop rather than something to
  /// retry.
  case signatureInvalid = "SIGNATURE_INVALID"

  /// The directory verified but its signed `expires_at` has passed. New whistles are paused until a
  /// newer document arrives, so a retry can succeed.
  case directoryExpired = "DIRECTORY_EXPIRED"

  /// The entry changed its opener DID since the user read it. The screen refreshes the entry and
  /// asks the user to check it and send again.
  case entryChanged = "ENTRY_CHANGED"

  /// The organisation verified fine but is not accepting whistles.
  case orgInactive = "ORG_INACTIVE"

  /// The directory verified, and this organisation is not in it.
  ///
  /// Distinct from `directoryUnavailable` on purpose: nothing is wrong with the network or the
  /// document, the entry has been withdrawn. Telling a source "we could not reach the directory"
  /// invites them to sit and retry over a connection that is working perfectly.
  case orgNotListed = "ORG_NOT_LISTED"

  /// No connectivity.
  case network = "NETWORK"

  /// Anything else.
  case generic = "GENERIC"

  /// Maps a domain error onto the whistle vocabulary.
  ///
  /// The four whistle-specific `AppError` cases carry the distinction the UI needs; everything
  /// else collapses to network or generic, because there is nothing more specific a source could
  /// act on.
  public init(_ error: AppError) {
    switch error {
    case .directoryUnavailable: self = .directoryUnavailable
    case .directorySignatureInvalid: self = .signatureInvalid
    case .directoryExpired: self = .directoryExpired
    case .directoryEntryChanged: self = .entryChanged
    case .organizationInactive: self = .orgInactive
    case .networkError: self = .network
    default: self = .generic
    }
  }

  /// Retrying is only worth offering when the failure could plausibly go away on its own.
  ///
  /// `orgNotListed` counts: a forced revalidation can pick up a newer document that carries the
  /// entry again.
  public var isRetryable: Bool {
    self == .directoryUnavailable || self == .directoryExpired || self == .network
      || self == .generic || self == .orgNotListed
  }

  /// The message for a failure while loading or refreshing the directory:
  /// `directoryMessageRes()`.
  public var directoryMessageKey: L10nKey {
    switch self {
    case .generic: .whistlesErrorGeneric
    default: sharedMessageKey
    }
  }

  /// The message for a failure while opening a whistle: `openMessageRes()`.
  public var openMessageKey: L10nKey {
    switch self {
    case .generic: .whistlesErrorOpenFailed
    default: sharedMessageKey
    }
  }

  /// The message for a failure while loading a single organisation: `organizationMessageRes()`.
  public var organizationMessageKey: L10nKey {
    switch self {
    case .generic: .errorStateBodyDevice
    default: sharedMessageKey
    }
  }

  /// The message the three mappings share for every case but `generic`.
  private var sharedMessageKey: L10nKey {
    switch self {
    case .directoryUnavailable: .whistlesErrorDirectoryUnavailable
    case .signatureInvalid: .whistlesErrorSignatureInvalid
    case .directoryExpired: .whistlesErrorDirectoryExpired
    case .entryChanged: .whistlesErrorEntryChanged
    case .orgInactive: .whistlesErrorOrgInactive
    case .orgNotListed: .whistlesErrorOrgNotListed
    case .network: .whistlesErrorNetwork
    case .generic: .whistlesErrorGeneric
    }
  }
}
