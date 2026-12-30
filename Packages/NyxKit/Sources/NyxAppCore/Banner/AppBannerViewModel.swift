import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import Observation

/// The banner above the screens: the connection strip first, then this phone's clock.
public enum AppBanner: Hashable, Sendable {
  case connection(ConnectionStrip)
  /// The clock of this phone is what stops frames from opening: quiet, and gone when one passes.
  case clockFault

  /// The banner to show, or nil for none.
  static func current(
    connection: ConnectionIndicator, mainTorNotice: MainTorNotice? = nil, isClockFault: Bool = false
  ) -> AppBanner? {
    if let strip = ConnectionStrip(connection, mainTorNotice: mainTorNotice) {
      return .connection(strip)
    }
    return isClockFault ? .clockFault : nil
  }
}

/// What the connection strip says. While all chats go through Tor and the socket is being dialled,
/// the strip says nothing for a short wait, then says so itself, and offers the Tor settings once
/// the wait has gone on for long.
public enum ConnectionStrip: Hashable, Sendable {
  case waitingForNetwork
  case connecting
  case mainTorConnecting
  case mainTorBridging
  case mainTorStalled

  /// The strip for `indicator`, or nil while it is hidden.
  init?(_ indicator: ConnectionIndicator, mainTorNotice: MainTorNotice?) {
    switch (indicator, mainTorNotice) {
    case (.hidden, _), (.connecting, .quiet?): return nil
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

/// What the app says at its top whatever screen is open: the state of the banner slot, and the
/// errors of the app, which it shows as notices.
@MainActor
@Observable
public final class AppBannerViewModel: BaseViewModel {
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
  @ObservationIgnored private let notifier: InAppNotifier
  @ObservationIgnored private let collectors = TaskBag()

  public init(
    errorHandler: any ErrorHandler,
    qrErrorProvider: any QrErrorProvider,
    notifier: InAppNotifier,
    observeConnection: @escaping @Sendable () -> AsyncStream<ConnectionIndicator>,
    observeMainTorNotice: @escaping @Sendable () -> AsyncStream<MainTorNotice?> = {
      AsyncStream { $0.finish() }
    },
    observeClockFault: @escaping @Sendable () -> AsyncStream<Bool> = {
      AsyncStream { $0.finish() }
    },
    openTorSettings: @escaping @MainActor @Sendable () -> Void = {}
  ) {
    self.errorHandler = errorHandler
    self.qrErrorProvider = qrErrorProvider
    self.notifier = notifier
    self.observeConnection = observeConnection
    self.observeMainTorNotice = observeMainTorNotice
    self.observeClockFault = observeClockFault
    self.openTorSettings = openTorSettings
    super.init(logCategory: .app, globalErrorHandler: errorHandler)
  }

  /// The banner to show now.
  public var banner: AppBanner? {
    AppBanner.current(
      connection: connection, mainTorNotice: mainTorNotice, isClockFault: isClockFault)
  }

  /// Starts showing the errors of the app and of the QR scanner. This view model is the one reader
  /// of `ErrorHandler.errorEvents`. Called once; later calls do nothing.
  public func start() {
    guard collectors.isEmpty else { return }
    let qrErrors = qrErrorProvider.qrErrors
    let errorEvents = errorHandler.errorEvents
    let notifier = notifier
    collectors.add(
      Task { @MainActor in
        for await message in qrErrors { notifier.show(.error, message.resolve()) }
      })
    collectors.add(
      Task { @MainActor in
        for await event in errorEvents {
          let action = event.action.map {
            NoticeAction(label: event.actionLabel ?? L10n.string(.errorActionRetry), perform: $0)
          }
          notifier.show(
            Notice(tone: .error, title: event.error.toBannerMessage().resolve(), action: action))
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
}
