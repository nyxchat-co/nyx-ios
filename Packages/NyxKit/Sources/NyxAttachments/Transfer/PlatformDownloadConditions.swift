import NyxDomain
import NyxNetwork
import os

/// `DownloadConditions` from the platform (`docs/protocols/attachments.md`, "On the device"): the
/// port of nyx-android's `data/attachments/transfer/PlatformDownloadConditions.kt`.
///
/// - **Foreground**: true from the process's return to the foreground to its leaving it
///   (`ApplicationProcessLifecycle`, Android's `ProcessLifecycleOwner` `ON_START` and `ON_STOP`),
///   for the whole app rather than per scene.
/// - **Network**: the path's kind, from an `NWPathMonitor` (`NWPathMonitorSource`): none while the
///   path is unsatisfied, which covers a network the system withholds from this app (cellular data
///   turned off for it, Wi-Fi denied to it), as Android's blocked status does; metered while the
///   path is expensive (cellular, a personal hotspot) or constrained (Low Data Mode), where Android
///   goes by `NET_CAPABILITY_NOT_METERED`; unmetered otherwise (`kindOf(_:)`, `docs/parity.md`).
///
/// Built only with the automatic downloads, after a PIN; the observer and the monitor are started
/// then and kept for the life of the object, one of each. Until the monitor first reports, the
/// network is `none` and the app is in the background, where Android reads the active network once
/// at construction; the first report comes as soon as the monitor starts.
public final class PlatformDownloadConditions: DownloadConditions {
  private let foregroundCell = StateCell(false)
  private let networkCell: StateCell<DownloadNetwork>
  private let paths: any NetworkPathSource

  /// The conditions of the app's process and its network path.
  public convenience init() {
    self.init(lifecycle: ApplicationProcessLifecycle(), paths: NWPathMonitorSource())
  }

  /// The conditions of `lifecycle` and `paths`, which tests drive.
  init(lifecycle: any ProcessLifecycle, paths: any NetworkPathSource) {
    self.paths = paths
    networkCell = StateCell(Self.kindOf(paths.currentPath))
    let foreground = foregroundCell
    let network = networkCell
    lifecycle.observe { inForeground in foreground.value = inForeground }
    // The source holds this handler until `deinit` stops it, which lets both go
    paths.start { network.value = Self.kindOf(paths.currentPath) }
  }

  deinit {
    paths.stop()
  }

  public var foreground: Bool { foregroundCell.value }

  public func observeForeground() -> AsyncStream<Bool> { foregroundCell.observe() }

  public var network: DownloadNetwork { networkCell.value }

  public func observeNetwork() -> AsyncStream<DownloadNetwork> { networkCell.observe() }

  /// The kind of a path read as `reading`; none for no reading yet.
  ///
  /// An unsatisfied path is none, blocked for this app or not. A satisfied path, or one that a
  /// connection brings up (an on-demand VPN), is metered when it is expensive or constrained and
  /// unmetered otherwise.
  static func kindOf(_ reading: NetworkPathReading?) -> DownloadNetwork {
    guard let reading, reading.status != .unsatisfied else { return .none }
    return reading.isExpensive || reading.isConstrained ? .metered : .unmetered
  }
}
