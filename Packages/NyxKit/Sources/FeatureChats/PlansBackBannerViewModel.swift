import Foundation
import NyxDomain
import Observation

/// "Subscriptions are available now" at the top of the app, for a person who met the store
/// without plans: at the setup step, or in Settings. It shows once the store has them, until the
/// person taps it, closes it, or holds a plan; each of these ends it for good. Only the "missed"
/// flag is kept, so after a restart the next look shows it again until then.
@MainActor
@Observable
public final class PlansBackBannerViewModel: BaseViewModel {
  public private(set) var isShown = false

  @ObservationIgnored private let isMissed: @MainActor () -> Bool
  @ObservationIgnored private let clearMissed: @MainActor () -> Void
  @ObservationIgnored private let status: @Sendable () async -> SubscriptionStatus
  @ObservationIgnored private let offers: @Sendable () async -> [SubscriptionOffer]
  @ObservationIgnored private let interval: Duration

  public init(
    isMissed: @escaping @MainActor () -> Bool, clearMissed: @escaping @MainActor () -> Void,
    status: @escaping @Sendable () async -> SubscriptionStatus,
    offers: @escaping @Sendable () async -> [SubscriptionOffer],
    interval: Duration = .seconds(30), globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.isMissed = isMissed
    self.clearMissed = clearMissed
    self.status = status
    self.offers = offers
    self.interval = interval
    super.init(logCategory: .app, globalErrorHandler: globalErrorHandler)
  }

  /// Looks at the store again; nothing is asked of it for a person who never missed it.
  public func refresh() async {
    guard isMissed() else {
      isShown = false
      return
    }
    let current = await status()
    if current.isLinked || current.tier == .active {
      onDismissed()
      return
    }
    guard current.wantsOffer else {
      isShown = false
      return
    }
    let found = !(await offers()).isEmpty
    isShown = found && isMissed()
  }

  /// A tap leads to the plans, so the banner has said what it had to.
  public func onOpened() {
    onDismissed()
  }

  public func onDismissed() {
    clearMissed()
    isShown = false
  }

  /// Follows the store while the bars are on screen.
  public func observe() async {
    while !Task.isCancelled {
      await refresh()
      try? await Task.sleep(for: interval)
    }
  }
}
