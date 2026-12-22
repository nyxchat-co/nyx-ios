import NyxL10n
import SwiftUI

/// How to delete the selected `count` messages: "Delete for me", and "Delete for everyone"
/// only when `canDeleteForEveryone`, the whole selection being ours to ask for. Each action says
/// what it does under its name. Delete for everyone is worded as the request it is: other apps may
/// ignore it and a copy may be saved, so nothing here says the message is gone for good.
///
/// `isWhistle` is set for messages in a whistle thread, where delete for me is the only way and
/// says that the organisation keeps what it received.
public struct DeleteMessagesSheet: View {
  let count: Int
  let canDeleteForEveryone: Bool
  let isWhistle: Bool
  let onDeleteForMe: () -> Void
  let onDeleteForEveryone: () -> Void
  let onDismiss: () -> Void

  public init(
    count: Int, canDeleteForEveryone: Bool, isWhistle: Bool,
    onDeleteForMe: @escaping () -> Void, onDeleteForEveryone: @escaping () -> Void,
    onDismiss: @escaping () -> Void
  ) {
    self.count = count
    self.canDeleteForEveryone = canDeleteForEveryone
    self.isWhistle = isWhistle
    self.onDeleteForMe = onDeleteForMe
    self.onDeleteForEveryone = onDeleteForEveryone
    self.onDismiss = onDismiss
  }

  public var body: some View {
    BottomSheetModal(
      title: L10n.plural(.messageDeleteTitle, count: count), onDismiss: onDismiss
    ) {
      VStack(spacing: 0) {
        ChatMenuItem(
          label: L10n.string(.messageDeleteForMe),
          caption: L10n.string(
            isWhistle ? .messageDeleteWhistleSupporting : .messageDeleteForMeSupporting),
          icon: .trash, action: onDeleteForMe)
        if canDeleteForEveryone {
          ChatMenuItem(
            label: L10n.string(.messageDeleteForEveryone),
            caption: L10n.string(.messageDeleteForEveryoneSupporting),
            icon: .trash, action: onDeleteForEveryone)
        }
        ChatMenuItem(label: L10n.string(.buttonCancel), icon: .x, action: onDismiss)
      }
      .padding(.horizontal, NyxDimensions.paddingSmall)
    }
  }
}
