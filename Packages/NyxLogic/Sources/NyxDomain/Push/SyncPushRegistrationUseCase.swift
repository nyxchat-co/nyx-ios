/// Registers, refreshes or unregisters this install's push registration on an authenticated
/// connection (`docs/protocols/push.md`, "Registration"). nyx-android's
/// `SyncPushRegistrationUseCase`; `WebSocketInitializer` runs it each time a connection is
/// authenticated, so it runs only inside a session a PIN opened.
public struct SyncPushRegistrationUseCase: NoParamsUseCase {
  private let repository: any PushRegistrationRepository

  public init(repository: any PushRegistrationRepository) {
    self.repository = repository
  }

  /// `PushRegistrationRepository.syncOnConnection()`; its failures come through.
  public func callAsFunction() async throws {
    try await repository.syncOnConnection()
  }
}
