/// The progress of one operation a view model runs: nyx-android's `ui/common/ViewModelState.kt`
/// `OperationState`.
public enum OperationState<Value> {
  /// Not started.
  case idle
  /// Running.
  case loading
  /// Finished with `Value`.
  case success(Value)
  /// Failed, with the failure's message.
  case error(message: String)
}

extension OperationState: Sendable where Value: Sendable {}

extension OperationState: Equatable where Value: Equatable {}
