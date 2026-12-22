import NyxDomain
import NyxFoundation
import NyxL10n
import Observation

/// The banner above the screens, in the order `AppContent` picks it: an error first, then the
/// connection strip, then this phone's clock.
public enum AppBanner: Hashable, Sendable {
  case error(BannerMessage)
  case connection(ConnectionStrip)
  /// The clock of this phone is what stops frames from opening: quiet, and gone when one passes.
  case clockFault

  /// The banner to show, or nil for none.
  static func current(
    errorMessage: BannerMessage?, connection: ConnectionIndicator,
    mainTorNotice: MainTorNotice? = nil, isClockFault: Bool = false
  ) -> AppBanner? {
    if let errorMessage { return .error(errorMessage) }
    if let strip = ConnectionStrip(connection, mainTorNotice: mainTorNotice) {
      return .connection(strip)
    }
    return isClockFault ? .clockFault : nil
  }
}

/// What the connection strip says. While all chats go through Tor and the socket is being dialled,
/// the strip says so itself, and offers the Tor settings once the wait has gone on for long.
public enum ConnectionStrip: Hashable, Sendable {
  case waitingForNetwork
  case connecting
  case mainTorConnecting
  case mainTorBridging
  case mainTorStalled

  /// The strip for `indicator`, or nil while it is hidden.
  init?(_ indicator: ConnectionIndicator, mainTorNotice: MainTorNotice?) {
    switch (indicator, mainTorNotice) {
    case (.hidden, _): return nil
    case (.waitingForNetwork, _): self = .waitingForNetwork
    case (.connecting, .connecting?): self = .mainTorConnecting
    case (.connecting, .bridging?): self = .mainTorBridging
    case (.connecting, .stalled?): self = .mainTorStalled
    case (.connecting, nil): self = .connecting
    }
  }

  var messageKey: L10nKey {
    switch self {
    case .waitingForNetwork: .connectionStripWaitingForNetwork
    case .connecting: .connectionStripConnecting
    case .mainTorConnecting: .mainTorBannerConnecting
    case .mainTorBridging: .mainTorBannerBridging
    case .mainTorStalled: .mainTorBannerStalled
    }
  }

  var offersTorSettings: Bool { self == .mainTorStalled }
}

/// What an error banner offers besides its text, such as a retry.
public struct BannerAction {
  public let label: String
  public let onClick: @MainActor @Sendable () -> Void
}

/// The app-wide banner's state: the connection strip and the error banner of nyx-android's
/// `AppViewModel`. Its device integrity half is FeatureLock's
/// `SecurityWarningViewModel`.
@MainActor
@Observable
public final class AppBannerViewModel: BaseViewModel {
  /// How long an error shows: Android's `delay(3000)`.
  static let errorDuration: Duration = .seconds(3)
  /// How long an error with an action shows, long enough for the person to reach the button.
  static let actionErrorDuration: Duration = .seconds(8)

  /// The error on the banner, until it times out or is dismissed.
  public private(set) var errorMessage: BannerMessage?
  /// The button of the error on the banner, if it offers one.
  public private(set) var errorAction: BannerAction?
  public private(set) var connection: ConnectionIndicator = .hidden
  /// Why the chats are not connected while all chats go through Tor, if they are not.
  public private(set) var mainTorNotice: MainTorNotice?
  /// A frame cannot open because of this phone's clock, and none has since
  /// (`WebSocketRepository.clockFault`).
  public private(set) var isClockFault = false

  @ObservationIgnored private let errorHandler: any ErrorHandler
  @ObservationIgnored private let qrErrorProvider: any QrErrorProvider
  @ObservationIgnored private let observeConnection:
    @Sendable () -> AsyncStream<ConnectionIndicator>
  @ObservationIgnored private let observeMainTorNotice: @Sendable () -> AsyncStream<MainTorNotice?>
  @ObservationIgnored private let observeClockFault: @Sendable () -> AsyncStream<Bool>
  @ObservationIgnored private let openTorSettings: @MainActor @Sendable () -> Void
  @ObservationIgnored private let clock: any Clock<Duration>
  @ObservationIgnored private let collectors = TaskBag()
  /// The wait that closes the banner on screen; a newer banner replaces it.
  @ObservationIgnored private var dismissTask: Task<Void, Never>?

  public init(
    errorHandler: any ErrorHandler,
    qrErrorProvider: any QrErrorProvider,
    observeConnection: @escaping @Sendable () -> AsyncStream<ConnectionIndicator>,
    observeMainTorNotice: @escaping @Sendable () -> AsyncStream<MainTorNotice?> = {
      AsyncStream { $0.finish() }
    },
    observeClockFault: @escaping @Sendable () -> AsyncStream<Bool> = {
      AsyncStream { $0.finish() }
    },
    openTorSettings: @escaping @MainActor @Sendable () -> Void = {},
    clock: any Clock<Duration> = ContinuousClock()
  ) {
    self.errorHandler = errorHandler
    self.qrErrorProvider = qrErrorProvider
    self.observeConnection = observeConnection
    self.observeMainTorNotice = observeMainTorNotice
    self.observeClockFault = observeClockFault
    self.openTorSettings = openTorSettings
    self.clock = clock
    super.init(logCategory: .app, globalErrorHandler: errorHandler)
  }

  /// The banner to show now.
  public var banner: AppBanner? {
    AppBanner.current(
      errorMessage: errorMessage, connection: connection, mainTorNotice: mainTorNotice,
      isClockFault: isClockFault)
  }

  /// Starts reading the errors of the app and of the QR scanner: Android's `collectQrErrors` and
  /// `collectErrorEvents`, which the view model's initializer starts. This view model is the one
  /// reader of `ErrorHandler.errorEvents`. Called once; later calls do nothing.
  public func start() {
    guard collectors.isEmpty else { return }
    let qrErrors = qrErrorProvider.qrErrors
    let errorEvents = errorHandler.errorEvents
    collectors.add(
      Task { @MainActor [weak self] in
        for await message in qrErrors { self?.showErrorMessage(message) }
      })
    collectors.add(
      Task { @MainActor [weak self] in
        for await event in errorEvents {
          let action = event.action.map {
            BannerAction(label: event.actionLabel ?? L10n.string(.errorActionRetry), onClick: $0)
          }
          self?.showErrorMessage(event.error.toBannerMessage(), action: action)
        }
      })
  }

  /// The strip's button was tapped: the Tor settings open.
  public func onOpenTorSettings() { openTorSettings() }

  /// Follows the connection strip and the clock while the caller runs: the root view's `.task`, as
  /// Android's `collectAsStateWithLifecycle` follows them while started.
  public func collectStatus() async {
    let indicators = observeConnection()
    let clockFaults = observeClockFault()
    let notices = observeMainTorNotice()
    let clockFollower = Task { @MainActor [weak self] in
      for await fault in clockFaults { self?.isClockFault = fault }
    }
    let noticeFollower = Task { @MainActor [weak self] in
      for await notice in notices { self?.mainTorNotice = notice }
    }
    await withTaskCancellationHandler {
      for await indicator in indicators { connection = indicator }
    } onCancel: {
      clockFollower.cancel()
      noticeFollower.cancel()
    }
    clockFollower.cancel()
    noticeFollower.cancel()
  }

  /// Shows `message` for three seconds, or eight when it offers an `action`; a newer message
  /// replaces it and its wait.
  public func showErrorMessage(_ message: BannerMessage, action: BannerAction? = nil) {
    dismissTask?.cancel()
    errorMessage = message
    errorAction = action
    let clock = clock
    let duration = action == nil ? Self.errorDuration : Self.actionErrorDuration
    dismissTask = launchWithErrorHandling { [weak self] in
      try await clock.sleep(for: duration)
      self?.dismissErrorMessage()
    }
  }

  public func dismissErrorMessage() {
    errorMessage = nil
    errorAction = nil
  }

  /// The banner's button was tapped: the banner goes and its action runs.
  public func onErrorActionClicked() {
    guard let action = errorAction else { return }
    dismissTask?.cancel()
    dismissErrorMessage()
    action.onClick()
  }
}
