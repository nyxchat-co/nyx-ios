import FeatureChat
import NyxDesignSystem
import SwiftUI

/// What a chat does with its close-whistle confirmation's answers: the `ChatViewModel` members
/// nyx-android's `ChatScreen` hands `CloseWhistleConfirmationModal`
/// (`viewModel::onCloseWhistleConfirmed`, `viewModel::onCloseWhistleDismissed`).
@MainActor
protocol ChatCloseWhistleHandling: AnyObject {
  func onCloseWhistleConfirmed()
  func onCloseWhistleDismissed()
}

extension ChatViewModel: ChatCloseWhistleHandling {}

/// The chat members its slots hand what they draw back to: the camera's and the close
/// confirmation's.
typealias ChatSlotHandling = ChatCameraHandling & ChatCloseWhistleHandling

/// The whistle components of NyxDesignSystem (S12.9) the chat draws through its slots
/// (`ChatScreenSlots`), as nyx-android's `ChatScreen` draws them, alike for every chat:
///
/// - The status banner under the header is `WhistleBanner`, as Android's `ChatStatusBanner` draws
///   it: the message FeatureChat picks for the conversation, in the error tone for a closed
///   whistle, a group we left and one we were removed from, in the neutral tone for a pending
///   whistle, with no action. A whistle that has waited long for Tor carries the way to the Tor
///   settings as its action. An active one-to-one chat, group or whistle shows none.
/// - The close confirmation is `CloseWhistleConfirmationModal`, whose Close goes to the chat's
///   `onCloseWhistleConfirmed()` and whose Cancel, scrim tap and escape go to its
///   `onCloseWhistleDismissed()`. The chat draws it while
///   `ChatUiState.showCloseWhistleConfirmation`, which only a live whistle's menu entry sets
///   (`canCloseWhistle`).
@MainActor
enum ChatWhistleSlots {
  /// What the status banner is drawn with.
  struct Banner: Equatable {
    let message: String
  }

  /// Where the close confirmation's answers go.
  struct CloseConfirmation {
    /// Close.
    let onConfirm: () -> Void
    /// Cancel, a tap on the scrim, VoiceOver's escape.
    let onDismiss: () -> Void
  }

  /// The banner saying `message`.
  static func banner(message: String) -> Banner {
    Banner(message: message)
  }

  /// The status banner drawn with `banner`, and `action` at its trailing edge when there is one.
  static func bannerView(_ banner: Banner, action: ChatStatusBannerAction?) -> AnyView {
    guard let action else {
      return AnyView(WhistleBanner(message: banner.message))
    }
    return AnyView(
      WhistleBanner(message: banner.message) {
        WhistleBannerAction(label: action.label, onClick: action.onClick)
      })
  }

  /// The close confirmation's answers, each to the member of `chat` Android's `ChatScreen` hands it
  /// to.
  static func closeConfirmation(for chat: some ChatCloseWhistleHandling) -> CloseConfirmation {
    CloseConfirmation(
      onConfirm: { chat.onCloseWhistleConfirmed() },
      onDismiss: { chat.onCloseWhistleDismissed() })
  }

  /// The close confirmation drawn with `answers`.
  static func closeConfirmationView(_ answers: CloseConfirmation) -> AnyView {
    AnyView(
      CloseWhistleConfirmationModal(onConfirm: answers.onConfirm, onDismiss: answers.onDismiss))
  }
}
