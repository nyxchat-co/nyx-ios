import Foundation
import NyxDomain
import NyxProtocol
import Observation

/// The "A new version is available" banner of the chat list: nyx-android's
/// `FlexibleUpdateViewModel`, without Play's download flow. The App Store updates the app, so the
/// banner has one button, which opens the app's App Store page.
///
/// The banner follows the soft update the mediator names at each AUTH, while the mediator still
/// takes this build (a required update has its own screen). An available update is dismissible and
/// stays hidden for that build and every older one. An urgent one (a security fix) has no close
/// button and shows again at every start. While the app has no App Store page the banner has no
/// button.
@MainActor
@Observable
public final class UpdateBannerViewModel: BaseViewModel {
  private var softUpdate: SoftUpdate?
  private var dismissedBuild: Int
  private var isUpdateRequired = false

  @ObservationIgnored private let observeSoftUpdate: @Sendable () -> AsyncStream<SoftUpdate?>
  @ObservationIgnored private let runningBuild: Int
  @ObservationIgnored private let storeURL: URL?
  @ObservationIgnored private let openURL: @Sendable (URL) async -> Bool
  @ObservationIgnored private let dismissals: any UpdateDismissals
  @ObservationIgnored private let observeUpdateRequired:
    @Sendable () -> AsyncStream<UpdateRequired?>

  /// - Parameters:
  ///   - storeURL: the App Store page of the app, nil while it has none.
  public init(
    observeSoftUpdate: @escaping @Sendable () -> AsyncStream<SoftUpdate?>,
    runningBuild: Int,
    storeURL: URL?,
    openURL: @escaping @Sendable (URL) async -> Bool,
    dismissals: any UpdateDismissals,
    observeUpdateRequired: @escaping @Sendable () -> AsyncStream<UpdateRequired?>,
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.observeSoftUpdate = observeSoftUpdate
    self.runningBuild = runningBuild
    self.storeURL = storeURL
    self.openURL = openURL
    self.dismissals = dismissals
    self.observeUpdateRequired = observeUpdateRequired
    dismissedBuild = dismissals.dismissedBuild()
    super.init(logCategory: .app, globalErrorHandler: globalErrorHandler)
  }

  /// The update the banner offers, or nil while it shows nothing.
  public var offer: SoftUpdate? {
    guard !isUpdateRequired, let softUpdate, softUpdate.build > Int64(runningBuild) else {
      return nil
    }
    if !softUpdate.isUrgent && softUpdate.build <= Int64(dismissedBuild) { return nil }
    return softUpdate
  }

  /// Whether the banner has a button: the app has an App Store page to open.
  public var hasStorePage: Bool { storeURL != nil }

  /// Follows the mediator's soft update and its ask for a required one until the caller's task is
  /// cancelled.
  public func observe() async {
    await withTaskGroup(of: Void.self) { group in
      group.addTask { [self] in
        for await soft in observeSoftUpdate() { await apply(soft: soft) }
      }
      group.addTask { [self] in
        for await required in observeUpdateRequired() { await apply(required: required) }
      }
    }
  }

  private func apply(soft: SoftUpdate?) { softUpdate = soft }

  private func apply(required: UpdateRequired?) { isUpdateRequired = required != nil }

  /// The banner's button: the app's App Store page.
  public func onUpdateTapped() {
    guard let storeURL else { return }
    launchWithErrorHandling { [self] in
      if await !openURL(storeURL) { log.warning("The App Store page did not open") }
    }
  }

  /// The banner's close of an available update: this build, and every older one, stays hidden. An
  /// urgent update has no close.
  public func onDismissed() {
    guard let offer, !offer.isUrgent else { return }
    let build = Int(offer.build)
    dismissals.dismiss(build: build)
    dismissedBuild = build
  }
}
