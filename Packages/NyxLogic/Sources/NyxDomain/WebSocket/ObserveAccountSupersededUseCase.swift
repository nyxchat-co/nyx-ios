/// Whether the account moved to another phone, so this one is blocked until it is erased.
public struct ObserveAccountSupersededUseCase: NoParamsSyncUseCase {
  private let repository: any AccountSupersededRepository

  public init(repository: any AccountSupersededRepository) {
    self.repository = repository
  }

  /// `AccountSupersededRepository.isSuperseded`, the current value first and then each change:
  /// Android's `StateFlow`. Each call returns a new stream, which ends when its reader is
  /// cancelled.
  public func callAsFunction() -> AsyncStream<Bool> {
    repository.observeIsSuperseded()
  }
}
