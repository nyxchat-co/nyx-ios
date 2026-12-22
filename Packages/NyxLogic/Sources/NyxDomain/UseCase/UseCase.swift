/// The base protocols of the domain's use cases.
///
/// A use case is called like a function, as Kotlin's `operator fun invoke` is: `useCase(params)`.
/// A Kotlin `suspend fun` is `async`, and any Kotlin function may throw, so each requirement
/// `throws`; a use case that cannot fail satisfies it with a method that does not throw.

/// A use case that takes `Params` and returns `Output`: Android's `UseCase<P, R>`.
public protocol UseCase<Params, Output>: Sendable {
  associatedtype Params
  associatedtype Output

  func callAsFunction(_ params: Params) async throws -> Output
}

/// A use case that takes nothing: Android's `NoParamsUseCase<R>`.
public protocol NoParamsUseCase<Output>: Sendable {
  associatedtype Output

  func callAsFunction() async throws -> Output
}

/// A synchronous use case that takes `Params`: Android's `SyncUseCase<P, R>`.
public protocol SyncUseCase<Params, Output>: Sendable {
  associatedtype Params
  associatedtype Output

  func callAsFunction(_ params: Params) throws -> Output
}

/// A synchronous use case that takes nothing: Android's `NoParamsSyncUseCase<R>`.
public protocol NoParamsSyncUseCase<Output>: Sendable {
  associatedtype Output

  func callAsFunction() throws -> Output
}
