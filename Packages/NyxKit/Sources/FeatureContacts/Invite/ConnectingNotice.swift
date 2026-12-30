import NyxDesignSystem
import NyxL10n
import SwiftUI

extension View {
  /// "Connecting..." for as long as a scan's flow waits for the connection, on whichever screen the
  /// person is.
  func connectingNotice(_ isConnecting: Bool) -> some View {
    modifier(ConnectingNotice(isConnecting: isConnecting))
  }
}

private struct ConnectingNotice: ViewModifier {
  let isConnecting: Bool

  @Environment(\.inAppNotifier) private var notifier

  /// It stays until the wait ends, so it has no clock of its own.
  private var notice: Notice {
    Notice(
      tone: .info, title: L10n.string(.connectionStripConnecting), isPastPinOnly: true,
      onDismiss: {})
  }

  func body(content: Content) -> some View {
    content
      .onChange(of: isConnecting) { _, isWaiting in
        if isWaiting { notifier?.show(notice) } else { notifier?.withdraw(notice) }
      }
      .onDisappear { if isConnecting { notifier?.withdraw(notice) } }
  }
}
