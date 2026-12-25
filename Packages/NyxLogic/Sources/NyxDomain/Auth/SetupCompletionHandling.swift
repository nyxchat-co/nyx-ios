/// What the About you screen and the restore screens tell once the account is on this phone, so the
/// session starts: nyx-android's `AuthenticationStateManager.onSetupCompleted()`, behind a protocol
/// so the tests can watch it.
public protocol SetupCompletionHandling: Sendable {
  /// Onboarding is complete: start the session (the database, Navia, the key gate, the mediator
  /// connection).
  ///
  /// - Throws: when the session cannot start, with the key gate closed again.
  @MainActor
  func onSetupCompleted() async throws

  /// The join of a linked device was given up after its session opened: ends the session and takes
  /// the setup state back. Returns once both are done, whatever becomes of the caller.
  @MainActor
  func onSetupAbandoned() async
}

extension AuthenticationStateManager: SetupCompletionHandling {}
