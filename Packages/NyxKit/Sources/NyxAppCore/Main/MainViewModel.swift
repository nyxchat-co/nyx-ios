import NyxDomain
import Observation

/// The four tabs of the main screen.
public enum BottomNavItem: String, Sendable, Hashable, CaseIterable {
  case chats = "CHATS"
  case whistles = "WHISTLES"
  case calls = "CALLS"
  case settings = "SETTINGS"
}

/// The main screen's view model: nyx-android's `MainViewModel`. It holds the unread count the
/// Chats tab's badge shows, and clears the notifications a tab lists when the tab is shown.
@MainActor
@Observable
public final class MainViewModel: BaseViewModel {
  /// The unread count, 0 until the stream has one and after the stream fails.
  public private(set) var unreadCount = 0

  @ObservationIgnored private let observeUnreadCount:
    any NoParamsSyncUseCase<AsyncThrowingStream<Int, any Error>>
  @ObservationIgnored private let clearIncomingNotifications: ClearIncomingNotificationsUseCase

  public init(
    observeUnreadCount: any NoParamsSyncUseCase<AsyncThrowingStream<Int, any Error>>,
    clearIncomingNotifications: ClearIncomingNotificationsUseCase
  ) {
    self.observeUnreadCount = observeUnreadCount
    self.clearIncomingNotifications = clearIncomingNotifications
    super.init(logCategory: .chat)
  }

  /// Follows the unread count until the caller is cancelled: Android's `stateIn` with
  /// `WhileSubscribed`, which runs the stream while the screen collects it. The main screen calls
  /// it from its `.task`.
  public func collectUnreadCount() async {
    do {
      for try await count in try observeUnreadCount() {
        unreadCount = count
      }
    } catch is CancellationError {
      // The screen went away.
    } catch {
      // A wrong badge, not a crash.
      log.warning("Unread count stream failed: \(errorTypeName(error))")
      unreadCount = 0
    }
  }

  /// Clears the notifications of what `tab` lists, each time it is shown: the Chats tab the chat,
  /// connection, wake, reaction and missed group call notifications, the Whistles tab the whistle
  /// one, the Calls tab those of missed and ended calls.
  public func onTabShown(_ tab: BottomNavItem) {
    let kinds: Set<NotificationKind>
    switch tab {
    case .chats: kinds = [.chat, .connection, .message, .reaction, .missedGroupCall]
    case .whistles: kinds = [.whistle]
    case .calls: kinds = [.missedCall, .callEnded]
    case .settings: return
    }
    clearIncomingNotifications(kinds)
  }
}
