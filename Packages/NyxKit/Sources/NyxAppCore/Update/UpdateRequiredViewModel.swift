import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import Observation

/// What the update screen and the chats read while the mediator no longer takes this build's
/// messages: the full-screen "Update Nyx to keep sending", its read-only dismissal and the button to the
/// App Store.
///
/// The ask is `WebSocketRepository.updateRequired`, raised by a session whose `min_client` is above
/// this build or by a forward NACKed `update_required`, and cleared by a session that asks for no
/// newer build or by the next forward the mediator takes. The connection redials every five minutes
/// while it is raised, so an update the user installs, or a lowered `min_client`, ends the screen
/// without a restart. Reading, receiving and ACKing carry on whatever shows; a send queued meanwhile
/// is held by the outbox and never dropped.
///
/// The flag is followed by `observe()`, which the app's root runs for as long as it is on screen;
/// nothing starts in the initializer.
@MainActor
@Observable
public final class UpdateRequiredViewModel: BaseViewModel {
  /// What the screen shows now.
  public private(set) var notice = UpdateNotice()

  @ObservationIgnored private let observeUpdateRequired:
    @Sendable () -> AsyncStream<UpdateRequired?>
  @ObservationIgnored private let storeURL: URL?
  @ObservationIgnored private let openURL: @Sendable (URL) async -> Bool

  /// - Parameter storeURL: the App Store page of the app, nil while it has none.
  public init(
    observeUpdateRequired: @escaping @Sendable () -> AsyncStream<UpdateRequired?>,
    storeURL: URL?,
    openURL: @escaping @Sendable (URL) async -> Bool,
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.observeUpdateRequired = observeUpdateRequired
    self.storeURL = storeURL
    self.openURL = openURL
    super.init(logCategory: .app, globalErrorHandler: globalErrorHandler)
  }

  /// Whether the update button has a page to open: a build without an App Store page, such as a
  /// TestFlight one, shows the notice without it.
  public var offersUpdate: Bool { storeURL != nil }

  /// The full-screen update screen shows.
  public var showsFullScreen: Bool { notice.showsFullScreen }

  /// The strip above the read-only app shows: its way back to the App Store.
  public var showsReadOnlyStrip: Bool { notice.isReadOnly }

  /// Follows the mediator's ask until the caller's task is cancelled.
  public func observe() async {
    for await required in observeUpdateRequired() {
      notice.apply(required)
    }
  }

  /// "Read only for now": the app opens, with sending held.
  public func onDismissed() {
    notice.dismissFullScreen()
  }

  /// The button: opens the app's App Store page.
  public func onUpdateClicked() {
    guard let storeURL else { return }
    launchWithErrorHandling { [self] in
      if await !openURL(storeURL) { log.warning("The App Store page did not open") }
    }
  }
}
