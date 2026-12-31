import FeatureChats
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import Observation

extension Notice {
  /// What a change of the level asked for outside Settings did not do. It is not for the PIN
  /// screen: a lock drops it.
  static func levelFailure(_ key: L10nKey) -> Notice {
    Notice(tone: .error, title: L10n.string(key), isPastPinOnly: true)
  }
}

/// The offer of Standard and what its buttons do: nyx-android's `StandardOfferViewModel`. Nothing
/// here switches without a tap.
@MainActor
@Observable
public final class StandardOfferViewModel {
  /// Nil while there is nothing to offer, and while a switch runs.
  public var offer: StandardOffer? { switching ? nil : current }

  private var current: StandardOffer?
  private var switching = false
  /// How long ago the sheet came to the front; nil before it did.
  @ObservationIgnored private var shownFor: (() -> Duration)?

  @ObservationIgnored private let observeOffer: @Sendable () -> AsyncStream<StandardOffer?>
  @ObservationIgnored private let keepWaiting: @Sendable () -> Void
  @ObservationIgnored private let switchToStandard: @Sendable () async -> PrivacyLevelResult?
  @ObservationIgnored private let openSettings: @MainActor () -> Void
  @ObservationIgnored private let report: @MainActor (L10nKey) -> Void
  /// Takes the time now, and answers how long ago that was.
  @ObservationIgnored private let stopwatch: () -> () -> Duration

  public init<C: Clock>(
    observeOffer: @escaping @Sendable () -> AsyncStream<StandardOffer?>,
    keepWaiting: @escaping @Sendable () -> Void,
    switchToStandard: @escaping @Sendable () async -> PrivacyLevelResult?,
    openSettings: @escaping @MainActor () -> Void,
    report: @escaping @MainActor (L10nKey) -> Void,
    clock: C = ContinuousClock()
  ) where C.Duration == Duration {
    self.observeOffer = observeOffer
    self.keepWaiting = keepWaiting
    self.switchToStandard = switchToStandard
    self.openSettings = openSettings
    self.report = report
    stopwatch = {
      let start = clock.now
      return { start.duration(to: clock.now) }
    }
  }

  /// Follows the offer for as long as the caller runs: the root view's `.task`.
  public func observe() async {
    for await offer in observeOffer() { current = offer }
  }

  /// The sheet came on screen, or a system controller is over it: its dead time starts over.
  public func onShown() { shownFor = stopwatch() }

  /// A tap in the first moment in front was meant for what was there before.
  private var takesTouches: Bool {
    guard let shownFor else { return false }
    return shownFor() >= AppConstants.Mediator.standardOfferDeadTime
  }

  public func onKeepWaiting() {
    guard takesTouches else { return }
    keepWaiting()
  }

  /// The settings stand where the sheet was, so it waits like "Keep waiting".
  public func onOpenSettings() {
    guard takesTouches else { return }
    keepWaiting()
    openSettings()
  }

  /// The change runs on a task of its own, so leaving the screen does not cut it short.
  public func onSwitchToStandard() {
    guard takesTouches, !switching else { return }
    switching = true
    let switchToStandard = switchToStandard
    Task {
      if let key = await switchToStandard()?.failureKey { report(key) }
      switching = false
    }
  }
}
