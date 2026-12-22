/// The outcome of an operation of the app's domain: the port of nyx-android's sealed class
/// `Result`, a success with its value, a failure with its `AppError`,
/// or an operation still in progress.
///
/// Named `AppResult` so that it does not shadow the standard library's `Result` in the modules
/// that import this one.
public enum AppResult<Value> {
  /// The operation succeeded with `Value`.
  case success(Value)
  /// The operation failed.
  case error(AppError)
  /// The operation is in progress.
  case loading
}

extension AppResult: Sendable where Value: Sendable {}

extension AppResult {
  /// Runs `action` with the value when this is a success.
  ///
  /// - Returns: This result, for chaining.
  @discardableResult
  public func onSuccess(_ action: (Value) throws -> Void) rethrows -> AppResult<Value> {
    if case .success(let value) = self { try action(value) }
    return self
  }

  /// Runs `action` with the error when this is a failure.
  ///
  /// - Returns: This result, for chaining.
  @discardableResult
  public func onError(_ action: (AppError) throws -> Void) rethrows -> AppResult<Value> {
    if case .error(let error) = self { try action(error) }
    return self
  }

  /// A success with `transform` applied to the value; a failure or `loading` as it is.
  public func map<T>(_ transform: (Value) throws -> T) rethrows -> AppResult<T> {
    switch self {
    case .success(let value): .success(try transform(value))
    case .error(let error): .error(error)
    case .loading: .loading
    }
  }

  /// The value of a success, or nil (Android's `getOrNull`).
  public var value: Value? {
    if case .success(let value) = self { value } else { nil }
  }

  /// The value of a success, or `defaultValue` (Android's `getOrDefault`).
  public func value(or defaultValue: Value) -> Value {
    value ?? defaultValue
  }

  /// This result, or the `CancellationError` it failed with thrown.
  ///
  /// `NaviaRepositoryImpl` and the repositories over it answer a cancelled call as an error whose
  /// `cause` is the `CancellationError`, where Android's rethrow `CancellationException`; a
  /// consumer that would otherwise record, log or retry the failure throws it on with this.
  ///
  /// - Throws: `CancellationError` when this is an error caused by one.
  public func rethrowingCancellation() throws -> AppResult<Value> {
    if case .error(let error) = self, error.cause is CancellationError {
      throw CancellationError()
    }
    return self
  }
}
