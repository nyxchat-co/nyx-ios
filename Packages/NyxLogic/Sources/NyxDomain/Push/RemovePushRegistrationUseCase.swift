/// Takes this install's push registration away at logout (`docs/protocols/push.md`,
/// "Registration"): the unregister while the socket is up, then the push token, both device push
/// keys and the push state. nyx-android's `RemovePushRegistrationUseCase`;
/// `AuthenticationStateManager` runs it before the session ends.
public struct RemovePushRegistrationUseCase: NoParamsUseCase {
  private let repository: any PushRegistrationRepository

  public init(repository: any PushRegistrationRepository) {
    self.repository = repository
  }

  /// `PushRegistrationRepository.removeRegistration()`, which never throws.
  public func callAsFunction() async {
    await repository.removeRegistration()
  }
}
