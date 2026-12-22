import NyxDomain
import NyxFoundation
import Observation

/// What the sheet of an opened verification link shows.
public enum VerifyLinkUiState: Sendable, Equatable, CustomStringConvertible {
  /// No link waits.
  case idle
  /// The link is the contact's for the chat `conversationId`: ask whether to verify it.
  case confirm(conversationId: String, contactName: String)
  /// The link is one this device made for a contact.
  case own
  /// The link matches no contact's current security code.
  case noMatch

  /// The case only: the name is the contact's.
  public var description: String {
    switch self {
    case .idle: "idle"
    case .confirm: "confirm"
    case .own: "own"
    case .noMatch: "noMatch"
    }
  }
}

/// The sheet of a verification link opened from outside Nyx (`PendingVerifyLinkStore`): nyx-android's
/// `VerifyLinkViewModel`. The link is read, and the chats looked at, only while the host runs
/// `observe()`, and that is only past the PIN: a link that arrives while the app is locked waits
/// in the store untouched.
@MainActor
@Observable
public final class VerifyLinkViewModel: BaseViewModel {
  public private(set) var state = VerifyLinkUiState.idle

  private let store: PendingVerifyLinkStore
  private let resolveVerifyLink: ResolveVerifyLinkUseCase
  private let confirmVerifyLink: ConfirmVerifyLinkUseCase
  /// A lookup or a write that fails while the app is locked says nothing of the link: the lock
  /// closed the database under it, and the link waits for the next PIN.
  private let isLocked: () -> Bool

  public init(
    store: PendingVerifyLinkStore, resolveVerifyLink: ResolveVerifyLinkUseCase,
    confirmVerifyLink: ConfirmVerifyLinkUseCase, isLocked: @escaping () -> Bool
  ) {
    self.store = store
    self.resolveVerifyLink = resolveVerifyLink
    self.confirmVerifyLink = confirmVerifyLink
    self.isLocked = isLocked
    super.init(logCategory: .contacts)
  }

  /// Follows the waiting link until the host goes away.
  public func observe() async {
    for await link in store.awaiting {
      guard let link else {
        state = .idle
        continue
      }
      do {
        switch try await resolveVerifyLink(link) {
        case .match(let conversationId, let contactName):
          state = .confirm(conversationId: conversationId, contactName: contactName)
        case .own: state = .own
        case .none: state = .noMatch
        }
      } catch is CancellationError {
        return
      } catch {
        log.warning("A verification link could not be looked up: \(errorTypeName(error))")
        if !isLocked() { store.cancel() }
        state = .idle
      }
    }
  }

  /// The user confirmed the sheet: `conversationId` is verified and the link is forgotten,
  /// unless the lock came first.
  public func onConfirmed(_ conversationId: String) {
    launchWithErrorHandling { [self] in
      do {
        try await confirmVerifyLink(conversationId)
      } catch {
        if !isLocked() { store.cancel() }
        throw error
      }
      store.cancel()
    }
  }

  /// The user closed the sheet: the link is forgotten.
  public func onDismissed() {
    store.cancel()
  }
}
