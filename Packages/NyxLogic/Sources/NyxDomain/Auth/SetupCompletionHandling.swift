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

  /// Sets the in-memory setup flag only, as a join that is given up takes it back.
  @MainActor
  func setSetupCompletedState(_ completed: Bool)
}

extension AuthenticationStateManager: SetupCompletionHandling {}
