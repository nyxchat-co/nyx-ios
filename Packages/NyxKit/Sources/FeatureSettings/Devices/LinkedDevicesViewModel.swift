import NyxDesignSystem
import NyxDomain
import NyxL10n
import Observation

/// What the Linked devices screen says after a scan, a link or a removal.
public enum LinkedDevicesNotice: Sendable, Equatable {
  case linked
  case failed
  case notACode
  case unreachedOnRemove

  var key: L10nKey {
    switch self {
    case .linked: .linkedDevicesNoticeLinked
    case .failed: .linkedDevicesNoticeFailed
    case .notACode: .linkedDevicesNoticeNotACode
    case .unreachedOnRemove: .linkedDevicesNoticeUnreached
    }
  }
}

extension LinkRefusal {
  var key: L10nKey {
    switch self {
    case .notMain: .linkedDevicesRefusalNotMain
    case .noSubscription: .linkedDevicesRefusalNoSubscription
    case .levelBelow: .linkedDevicesRefusalLevel
    case .limit: .linkedDevicesRefusalLimit
    case .alreadyLinked: .linkedDevicesRefusalAlready
    }
  }
}

/// Where a linked device is with the history it asks its main device for over the LAN.
public enum HistoryStep: Sendable, Equatable {
  case idle
  case running
  case done
  case notOnNetwork
  case mainAway
  case failed

  var failureKey: L10nKey? {
    switch self {
    case .notOnNetwork: .linkedDevicesHistoryNotOnNetwork
    case .mainAway: .linkedDevicesHistoryMainAway
    case .failed: .linkedDevicesHistoryFailed
    case .idle, .running, .done: nil
    }
  }
}

/// What the Linked devices screen shows: nyx-android's `LinkedDevicesUiState`.
public struct LinkedDevicesUiState: Sendable, Equatable {
  public var isMain = true
  public var devices: [LinkedDeviceRow] = []
  public var scanning = false
  public var refusal: LinkRefusal?
  public var notice: LinkedDevicesNotice?
  public var removing: LinkedDeviceRow?
  public var busy = false
  /// A link is under way: from the scan until the new device is ready, ended by it failing, a
  /// timeout or Cancel.
  public var linking = false
  public var history = HistoryStep.idle

  public init() {}
}

/// Settings, Linked devices: the main device's list of linked devices, the scanner that links a
/// new one and the removal of one. Linking and removing each go through the PIN step-up.
@MainActor
@Observable
public final class LinkedDevicesViewModel: BaseViewModel {
  static let refreshInterval: Duration = .seconds(3)

  public private(set) var state = LinkedDevicesUiState()

  /// The PIN prompt this screen asks through.
  @ObservationIgnored public let stepUp: PinStepUpPrompt

  @ObservationIgnored private let service: any LinkedDevicesService
  @ObservationIgnored private let historyFetcher: (any HistoryFetcher)?

  public init(
    service: any LinkedDevicesService, pinStepUp: PinStepUp,
    history: (any HistoryFetcher)? = nil, globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.service = service
    historyFetcher = history
    stepUp = pinStepUp.prompt()
    super.init(logCategory: .settings, globalErrorHandler: globalErrorHandler)
  }

  @ObservationIgnored private var linkTask: Task<Void, Never>?

  /// Reads the account's devices; a device that answers the link shows up with its name. A pair
  /// that no running link owns is dropped first, and a link that failed while the screen was away
  /// is told once.
  public func refresh() async {
    state.isMain = await service.isMain()
    if state.isMain { await service.dropStale() }
    state.devices = await service.devices()
    let stage = await service.linkStage()
    state.linking = stage.active
    if stage == .failed {
      state.notice = .failed
      await service.failureShown()
    }
  }

  /// Follows the list while the screen is up, as a device answers a while after it was scanned.
  public func watch() async {
    while !Task.isCancelled {
      await refresh()
      try? await Task.sleep(for: Self.refreshInterval)
    }
  }

  public func onLinkClicked() {
    state.scanning = true
    state.refusal = nil
    state.notice = nil
  }

  public func onScanCancelled() {
    state.scanning = false
  }

  /// The camera read `text`. A refusal or a bad code ends the scan with the reason; a good one
  /// asks for the PIN.
  public func onCodeScanned(_ text: String) {
    guard state.scanning else { return }
    state.scanning = false
    launchWithErrorHandling { [self] in
      switch await service.check(text) {
      case .notACode: state.notice = .notACode
      case .refused(let refusal): state.refusal = refusal
      case .ok(let code): stepUp.require { [self] in startLink(code) }
      }
    }
  }

  private func startLink(_ code: LinkCode) {
    state.busy = true
    linkTask = launchWithErrorHandling { [self] in
      defer { state.busy = false }
      let outcome = await service.link(code)
      if Task.isCancelled { return }
      switch outcome {
      case .linked: state.notice = .linked
      case .failed: state.notice = .failed
      case .refused(let refusal): state.refusal = refusal
      }
      await refresh()
    }
  }

  /// Cancel while a link is under way: the pair is dropped, nothing more is sent and the screen is
  /// back to its link button.
  public func onLinkCancelled() {
    linkTask?.cancel()
    state.busy = false
    state.linking = false
    state.notice = nil
    launchWithErrorHandling { [self] in
      await service.cancelLink()
      await refresh()
    }
  }

  public func onRemoveClicked(_ row: LinkedDeviceRow) {
    state.removing = row
  }

  public func onRemoveDismissed() {
    state.removing = nil
  }

  public func onRemoveConfirmed() {
    guard let row = state.removing else { return }
    state.removing = nil
    stepUp.require { [self] in
      launchWithErrorHandling { [self] in
        if await service.unlink(row.id) == .removedUnreached { state.notice = .unreachedOnRemove }
        await refresh()
      }
    }
  }

  /// Whether this screen can ask for the history at all.
  public var offersHistory: Bool { historyFetcher != nil }

  /// A linked device asks for the history its snapshot left out; the main device must be on the
  /// same network.
  public func onHistoryClicked() {
    guard let historyFetcher, state.history != .running else { return }
    state.history = .running
    launchWithErrorHandling { [self] in
      switch await historyFetcher.fetch() {
      case .done: state.history = .done
      case .noMainDevice, .failed: state.history = .failed
      case .mainAway: state.history = .mainAway
      case .notOnNetwork: state.history = .notOnNetwork
      }
    }
  }

  public func onNoticeDismissed() {
    state.notice = nil
    state.refusal = nil
  }
}
