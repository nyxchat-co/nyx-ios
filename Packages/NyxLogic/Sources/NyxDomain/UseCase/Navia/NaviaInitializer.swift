import NyxFoundation

/// Manages the initialization and lifecycle of Navia DIDComm.
///
/// Talks to Navia only through `NaviaRepository`; DIDComm operations themselves run in the
/// data-layer repositories, which take `NaviaRepository` directly.
///
/// It:
/// - initializes Navia when the user is authenticated;
/// - cleans up Navia's resources on logout;
/// - tells the UI how far initialization got.
///
/// So Navia is only available once the user has completed setup and has a valid session.
public final class NaviaInitializer: Sendable {
  /// How far Navia's initialization got.
  public enum NaviaState: Sendable, Hashable {
    case uninitialized
    case initializing
    case initialized
    case error(message: String)
  }

  private let naviaRepository: any NaviaRepository
  private let log: NyxLog
  private let state = StateCell(NaviaState.uninitialized)

  public convenience init(naviaRepository: any NaviaRepository) {
    self.init(naviaRepository: naviaRepository, log: NyxLog(.navia))
  }

  init(naviaRepository: any NaviaRepository, log: NyxLog) {
    self.naviaRepository = naviaRepository
    self.log = log
  }

  /// The current state: Android's `StateFlow` value.
  public var naviaState: NaviaState { state.value }

  /// The current state first, then each change.
  public func observeNaviaState() -> AsyncStream<NaviaState> {
    state.observe()
  }

  public var isNaviaReady: Bool { state.value == .initialized }

  /// Returns once Navia is initialized, at once when it already is. A state of `.error` or
  /// `.uninitialized` is not the end: the wait goes on for the next attempt or login.
  ///
  /// - Throws: `CancellationError` when the calling task is cancelled first.
  public func waitUntilInitialized() async throws {
    for await state in observeNaviaState() where state == .initialized { return }
    // The stream ends only with the caller's cancellation
    throw CancellationError()
  }

  /// Initializes Navia for an authenticated user: when the user completes the PIN setup, and when
  /// they log in with the PIN or biometrics.
  ///
  /// - Returns: True once Navia is initialized, at once when it already was; false when the
  ///   initialization failed, with the state `.error`.
  /// - Throws: `CancellationError` when the calling task is cancelled mid-initialization; the
  ///   state is reset to `.uninitialized` before it propagates.
  public func initializeForAuthenticatedUser() async throws -> Bool {
    log.debug("Initializing Navia for authenticated user")

    // Not again once initialized.
    if state.value == .initialized {
      log.debug("Navia already initialized")
      return true
    }

    state.value = .initializing

    do {
      try await naviaRepository.initialize()

      state.value = .initialized
      log.debug("Navia initialized successfully for authenticated user")
      return true
    } catch let cancellation as CancellationError {
      // A cancelled attempt is not a failure: it leaves no error behind and steps out of
      // initializing, so the next initialize call starts clean.
      state.value = .uninitialized
      throw cancellation
    } catch {
      // Logged by type only, never with the error's message or the error itself: the message of a
      // Navia failure can carry DIDs or paths.
      log.error("Failed to initialize Navia: \(errorTypeName(error))")
      state.value = .error(
        message: "Failed to initialize Navia: \(throwableMessage(error) ?? "null")")
      return false
    }
  }

  /// Cleans up Navia's resources when the user logs out, so Navia is not accessible while the user
  /// is not authenticated.
  ///
  /// Closes Navia whatever `naviaState` says. Navia can be open while the state is `.error` (the
  /// mediator dial opened it lazily after a failed initialise) or `.initializing`, and a lock must
  /// close it either way. Closing is idempotent: it destroys whatever instance is open and resets,
  /// so a Navia that was never opened costs nothing. The state is `.uninitialized` afterwards, a
  /// cancelled caller's included.
  ///
  /// This does not stop an initialise that is still pending; the caller has to cancel it first, as
  /// the authentication state does with the one a login started. An initialise that is not
  /// cancelled leaves two residuals:
  /// - If it holds Navia's lock when the close arrives, the close waits and destroys what it
  ///   opened, but the initialise can then set `.initialized` after this reset, although Navia is
  ///   closed. The next login finds "already initialized", and the dial opens Navia lazily.
  /// - If the close takes Navia's lock before the initialise asks for it, the initialise opens
  ///   Navia after the close and sets `.initialized`, so Navia is open behind the lock, not only
  ///   mislabelled.
  public func cleanupOnLogout() async {
    log.debug("Cleaning up Navia on logout")

    await naviaRepository.close()
    log.debug("Navia cleaned up successfully")
    state.value = .uninitialized
  }

  /// Initializes Navia again after an error, for the UI to retry a failed initialization.
  ///
  /// - Returns: What `initializeForAuthenticatedUser()` returned, or false without trying outside
  ///   the `.error` state.
  /// - Throws: `CancellationError` only.
  public func retryInitialization() async throws -> Bool {
    if case .error = state.value {
      return try await initializeForAuthenticatedUser()
    }
    return false
  }
}
