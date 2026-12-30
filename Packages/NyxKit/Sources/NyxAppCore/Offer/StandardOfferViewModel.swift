import FeatureChats
import NyxDomain
import NyxL10n
import Observation

/// The offer of Standard and what its buttons do: nyx-android's `StandardOfferViewModel`. Nothing
/// here switches without a tap.
@MainActor
@Observable
public final class StandardOfferViewModel {
  /// Nil while there is nothing to offer, and while a switch runs.
  public var offer: StandardOffer? { switching ? nil : current }

  private var current: StandardOffer?
  private var switching = false

  @ObservationIgnored private let observeOffer: @Sendable () -> AsyncStream<StandardOffer?>
  @ObservationIgnored private let keepWaiting: @Sendable () -> Void
  @ObservationIgnored private let switchToStandard: @Sendable () async -> PrivacyLevelResult?
  @ObservationIgnored private let openSettings: @MainActor () -> Void
  @ObservationIgnored private let report: @MainActor (L10nKey) -> Void

  public init(
    observeOffer: @escaping @Sendable () -> AsyncStream<StandardOffer?>,
    keepWaiting: @escaping @Sendable () -> Void,
    switchToStandard: @escaping @Sendable () async -> PrivacyLevelResult?,
    openSettings: @escaping @MainActor () -> Void,
    report: @escaping @MainActor (L10nKey) -> Void
  ) {
    self.observeOffer = observeOffer
    self.keepWaiting = keepWaiting
    self.switchToStandard = switchToStandard
    self.openSettings = openSettings
    self.report = report
  }

  /// Follows the offer for as long as the caller runs: the root view's `.task`.
  public func observe() async {
    for await offer in observeOffer() { current = offer }
  }

  public func onKeepWaiting() { keepWaiting() }

  /// The settings stand where the sheet was, so it waits like "Keep waiting".
  public func onOpenSettings() {
    keepWaiting()
    openSettings()
  }

  /// The change runs on a task of its own, so leaving the screen does not cut it short.
  public func onSwitchToStandard() {
    guard !switching else { return }
    switching = true
    let switchToStandard = switchToStandard
    Task {
      if let key = await switchToStandard()?.failureKey { report(key) }
      switching = false
    }
  }
}
