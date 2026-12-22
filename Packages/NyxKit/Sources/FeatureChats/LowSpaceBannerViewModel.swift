import NyxDomain
import Observation

/// The "Phone is almost full" banner at the top of the chat list.
///
/// The free space is read by `refresh()`, which the list calls each time it comes on screen, and
/// the use case reads the file system off the main actor. A read that a newer one, or a dismissal,
/// overtakes is dropped, so a banner the user just closed does not come back with a read that
/// began before it.
@MainActor
@Observable
public final class LowSpaceBannerViewModel: BaseViewModel {
  /// What the banner says, or nil while the phone has room or the user closed it.
  public private(set) var banner: LowSpaceBanner?

  private let getBanner: GetLowSpaceBannerUseCase
  private let dismissBanner: DismissLowSpaceBannerUseCase

  @ObservationIgnored private var refreshJob: Task<Void, Never>?

  public init(
    getBanner: GetLowSpaceBannerUseCase, dismissBanner: DismissLowSpaceBannerUseCase,
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.getBanner = getBanner
    self.dismissBanner = dismissBanner
    super.init(logCategory: .chat, globalErrorHandler: globalErrorHandler)
  }

  /// Looks at the free space again.
  public func refresh() {
    refreshJob?.cancel()
    refreshJob = launchWithErrorHandling { [self] in
      do {
        let current = try await getBanner()
        try Task.checkCancellation()
        banner = current
      } catch let cancellation as CancellationError {
        throw cancellation
      } catch {
        log.warning("Free space not read: \(errorTypeName(error))")
        banner = nil
      }
    }
  }

  /// Hides the banner for 7 days.
  public func onDismissed() {
    refreshJob?.cancel()
    dismissBanner()
    banner = nil
  }
}
