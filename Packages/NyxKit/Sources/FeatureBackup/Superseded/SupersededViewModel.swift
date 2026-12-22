import Foundation
import NyxDomain
import NyxFoundation
import Observation

/// What the superseded screen shows.
public struct SupersededUiState: Sendable, Equatable {
  /// The "erase Nyx from this phone?" question is showing.
  public var confirming: Bool
  public var isErasing: Bool
  public var eraseFailed: Bool

  public init(confirming: Bool = false, isErasing: Bool = false, eraseFailed: Bool = false) {
    self.confirming = confirming
    self.isErasing = isErasing
    self.eraseFailed = eraseFailed
  }
}

/// The blocking screen of a phone whose account moved to another one (WebSocket close 4001):
/// nyx-android's `SupersededViewModel`. It has one action, erasing Nyx from this phone, after a
/// confirmation.
///
/// `RetireDeviceUseCase` comes through a closure: it reaches the database and Navia, which nothing
/// may build before the PIN opens the key gate. The flag is followed by `observe()`, which the
/// app's root runs for as long as it is on screen; nothing starts in the initializer.
@MainActor
@Observable
public final class SupersededViewModel: BaseViewModel {
  /// Whether the account moved to another phone.
  public private(set) var isSuperseded = false
  public private(set) var state = SupersededUiState()

  @ObservationIgnored private let observeSuperseded: ObserveAccountSupersededUseCase
  @ObservationIgnored private let retireDevice: @MainActor () -> RetireDeviceUseCase

  public init(
    observeSuperseded: ObserveAccountSupersededUseCase,
    retireDevice: @escaping @MainActor () -> RetireDeviceUseCase,
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.observeSuperseded = observeSuperseded
    self.retireDevice = retireDevice
    super.init(logCategory: .backup, globalErrorHandler: globalErrorHandler)
  }

  /// Follows the persistent flag until the caller's task is cancelled.
  public func observe() async {
    for await flag in observeSuperseded() {
      isSuperseded = flag
    }
  }

  /// The button: asks first, since an erase cannot be undone.
  public func onEraseClicked() {
    if state.isErasing { return }
    state = SupersededUiState(confirming: true)
  }

  public func onEraseDismissed() {
    if !state.isErasing { state = SupersededUiState() }
  }

  /// The user confirmed. The use case routes to Welcome itself once the phone is erased.
  public func onEraseConfirmed() {
    if state.isErasing { return }
    state = SupersededUiState(isErasing: true)
    launchWithErrorHandling { [self] in
      do {
        try await retireDevice()()
        // The phone is erased and the app is on Welcome; the next account starts clean.
        state = SupersededUiState()
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        log.warning("Erase failed: \(errorTypeName(error))")
        state = SupersededUiState(eraseFailed: true)
      }
    }
  }
}
