import Foundation
import NyxDomain
import Observation

/// The "Subscription ended" banner at the top of the app. It shows only while the mediator
/// enforces payment and the issuer said the subscription is over.
@MainActor
@Observable
public final class SubscriptionBannerViewModel: BaseViewModel {
  /// Whether the banner shows.
  public private(set) var isShown = false

  /// The person closed the banner: it stays away until the app starts again.
  @ObservationIgnored private var isDismissed = false
  @ObservationIgnored private let status: @Sendable () async -> SubscriptionStatus
  @ObservationIgnored private let interval: Duration

  public init(
    status: @escaping @Sendable () async -> SubscriptionStatus, interval: Duration = .seconds(30),
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.status = status
    self.interval = interval
    super.init(logCategory: .app, globalErrorHandler: globalErrorHandler)
  }

  /// Looks at the status again.
  public func refresh() async {
    let current = await status()
    isShown = !isDismissed && current.enforced && current.tier == .ended
  }

  public func onDismissed() {
    isDismissed = true
    isShown = false
  }

  /// Follows the status while the bars are on screen; the issuer can end the subscription at any
  /// session.
  public func observe() async {
    while !Task.isCancelled {
      await refresh()
      try? await Task.sleep(for: interval)
    }
  }
}
