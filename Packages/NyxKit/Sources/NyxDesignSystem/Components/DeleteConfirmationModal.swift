import NyxDomain
import NyxL10n
import SwiftUI

/// What a `DeleteConfirmationModal` deletes, which picks its message (`DeleteConfirmationType`).
public enum DeleteConfirmationType: CaseIterable, Sendable {
  /// A direct chat or a whistle.
  case chat
  /// A group we no longer take part in: deleting it removes only the copy on this device.
  case group
  /// An active group: deleting it leaves the group first, and tells its members
  /// (`docs/protocols/groups.md`, "Leaving and removal").
  case activeGroup
  /// A contact.
  case contact
  /// Several conversations at once, of any type: one answer for all of them.
  case selection

  /// The key of the message the modal shows for this type.
  public var messageKey: L10nKey {
    switch self {
    case .chat: return .deleteConfirmationChat
    case .group: return .deleteConfirmationGroup
    case .activeGroup: return .deleteConfirmationActiveGroup
    case .contact: return .deleteConfirmationContact
    case .selection: return .deleteConfirmationSelection
    }
  }
}

extension DeleteConfirmationType {
  /// What deleting a conversation of `conversationType` deletes: `getDeleteConfirmationType`. An
  /// ACTIVE group is left first, which `status` tells from a group we already left; a direct chat
  /// and a whistle are a chat; no conversation type is a contact.
  public init(conversationType: ConversationType?, status: ConversationStatus? = nil) {
    switch conversationType {
    case .group: self = status == .active ? .activeGroup : .group
    case .direct, .whistle, .noteToSelf: self = .chat
    case nil: self = .contact
    }
  }
}

/// The choice to also delete on the other side: a `label` for the unticked checkbox, and a `note`
/// under it, shown while it is ticked, that says what the request can and cannot do.
public struct AlsoDeleteChoice: Hashable, Sendable {
  public let label: String
  public let note: String

  public init(label: String, note: String) {
    self.label = label
    self.note = note
  }

  /// The choice for `count` conversations: of one `type` named `name`, or, for several, the general
  /// one. Nil for a type that has no other side (`alsoDeleteChoice`).
  public static func of(count: Int, type: ConversationType?, name: String?) -> AlsoDeleteChoice? {
    let shown = name ?? ""
    if count > 1 {
      return AlsoDeleteChoice(
        label: L10n.string(.deleteAlsoMany), note: L10n.string(.deleteAlsoManyNote))
    }
    switch type {
    case .direct:
      return AlsoDeleteChoice(
        label: L10n.string(.deleteAlsoDirect, shown),
        note: L10n.string(.deleteAlsoDirectNote, shown))
    case .group:
      return AlsoDeleteChoice(
        label: L10n.string(.deleteAlsoGroup), note: L10n.string(.deleteAlsoGroupNote))
    case .whistle:
      return AlsoDeleteChoice(
        label: L10n.string(.deleteAlsoWhistle, shown),
        note: L10n.string(.deleteAlsoWhistleNote, shown))
    case .noteToSelf, nil:
      return nil
    }
  }
}

/// The box of the "also delete" choice: it starts unticked at each opening, not where the last
/// one left it, and counts only when the choice is offered.
struct AlsoDeleteTick: Equatable {
  var checked = false

  mutating func reopen() { checked = false }

  func confirmed(offered: Bool) -> Bool { offered && checked }
}

/// The confirmation before deleting a chat, a group or a contact: a
/// red warning icon, the message of `itemType`, and Cancel and Delete side by side. Nothing is
/// drawn while `isVisible` is false.
///
/// With `alsoDelete` it offers one unticked checkbox, and `onDeleteConfirmed` is told whether it was
/// ticked. `message` and `confirmLabel` replace the type's message and the Delete label, and
/// `secondaryLabel` puts a second, quieter action under the buttons.
///
/// With `successors`, for the chat of a group we are the admin of, it asks who takes over, as leaving
/// does. `passesAdminOn` says, for several conversations at once, that such groups go to somebody
/// else.
///
/// Delete calls `onDeleteConfirmed`, then `onDismiss`. Cancel, a tap on the dimmed screen and
/// VoiceOver's escape gesture (Android's back press) call `onDismiss`.
///
/// It draws over the whole screen, so a screen places it above its content. Android blurs the
/// screen behind it when the caller passes a `HazeState`; this view draws no blur.
public struct DeleteConfirmationModal: View {
  @Environment(\.nyxTheme) private var theme

  let isVisible: Bool
  let itemType: DeleteConfirmationType
  let count: Int
  let title: String?
  let messageOverride: String?
  let confirmLabel: String?
  let alsoDelete: AlsoDeleteChoice?
  let secondaryLabel: String?
  let onSecondary: () -> Void
  let successors: SuccessorChoice?
  let onSuccessorChosen: (String) -> Void
  let passesAdminOn: Bool
  let onDeleteConfirmed: (_ alsoOnOtherSide: Bool) -> Void
  let onDismiss: () -> Void

  @State private var also = AlsoDeleteTick()

  /// `count` is how many conversations the answer covers; it is read for
  /// `DeleteConfirmationType.selection` only. `title` is a heading above the question.
  public init(
    isVisible: Bool,
    itemType: DeleteConfirmationType,
    count: Int = 1,
    title: String? = nil,
    message: String? = nil,
    confirmLabel: String? = nil,
    alsoDelete: AlsoDeleteChoice? = nil,
    secondaryLabel: String? = nil,
    onSecondary: @escaping () -> Void = {},
    successors: SuccessorChoice? = nil,
    onSuccessorChosen: @escaping (String) -> Void = { _ in },
    passesAdminOn: Bool = false,
    onDeleteConfirmed: @escaping (_ alsoOnOtherSide: Bool) -> Void,
    onDismiss: @escaping () -> Void
  ) {
    self.isVisible = isVisible
    self.itemType = itemType
    self.count = count
    self.title = title
    self.messageOverride = message
    self.confirmLabel = confirmLabel
    self.alsoDelete = alsoDelete
    self.secondaryLabel = secondaryLabel
    self.onSecondary = onSecondary
    self.successors = successors
    self.onSuccessorChosen = onSuccessorChosen
    self.passesAdminOn = passesAdminOn
    self.onDeleteConfirmed = onDeleteConfirmed
    self.onDismiss = onDismiss
  }

  /// The message shown: the caller's, or the type's, with the count in the selection's, and under
  /// it what becomes of the groups we are the admin of.
  var message: String {
    let question =
      messageOverride
      ?? (itemType == .selection
        ? L10n.string(itemType.messageKey, count) : L10n.string(itemType.messageKey))
    return passesAdminOn ? "\(question)\n\n\(L10n.string(.groupAdminAutomatic))" : question
  }

  public var body: some View {
    dialog
      // The box starts unticked at each opening, not where the last one left it
      .onChange(of: isVisible) { _, visible in if visible { also.reopen() } }
  }

  @ViewBuilder
  private var dialog: some View {
    if isVisible {
      BottomDialog(
        scrimColor: theme.colors.scrim,
        sheetColor: theme.colors.sheetGlassStrong,
        onScrimTap: onDismiss,
        onEscape: onDismiss
      ) {
        // spacedBy(25.dp), inside padding(horizontal = 40.dp, vertical = 40.dp) and a further
        // padding(bottom = 20.dp).
        VStack(spacing: NyxDimensions.sectionGap) {
          VStack(spacing: .ui(25)) {
            NyxIconView(
              icon: .alertTriangle,
              size: .ui(40),
              label: L10n.string(.contentDescDeleteWarning)
            )
            .foregroundStyle(theme.colors.errorText)
            if let title {
              Text(title)
                .nyxTextStyle(ComponentTextStyles.modalTitle)
                .foregroundStyle(theme.colors.content)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
            }
            Text(message)
              .nyxTextStyle(ComponentTextStyles.modalMessage)
              .foregroundStyle(theme.colors.content)
              .multilineTextAlignment(.center)
              .frame(maxWidth: .infinity)
          }
          if let successors {
            SuccessorChooser(choice: successors, alignment: .center, onChoose: onSuccessorChosen)
          }
          if let alsoDelete {
            AlsoDeleteRow(choice: alsoDelete, checked: $also.checked)
          }
          ModalButtons(
            primary: confirmLabel ?? L10n.string(.deleteConfirmationDelete),
            onPrimary: {
              onDeleteConfirmed(also.confirmed(offered: alsoDelete != nil))
              onDismiss()
            },
            cancel: L10n.string(.deleteConfirmationCancel), onCancel: onDismiss)
          if let secondaryLabel {
            Button {
              onSecondary()
              onDismiss()
            } label: {
              Text(secondaryLabel)
                .nyxTextStyle(ComponentTextStyles.infoModalSecondary)
                .foregroundStyle(theme.colors.content)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: NyxDimensions.minTouchTarget)
            }
            .buttonStyle(.plain)
          }
        }
        .frame(maxWidth: .infinity)
        .padding(EdgeInsets(top: .ui(40), leading: .ui(40), bottom: .ui(60), trailing: .ui(40)))
      }
    }
  }
}

/// The unticked checkbox of `choice`, with its note under it while it is ticked.
private struct AlsoDeleteRow: View {
  @Environment(\.nyxTheme) private var theme

  let choice: AlsoDeleteChoice
  @Binding var checked: Bool

  var body: some View {
    VStack(spacing: .ui(8)) {
      Button {
        checked.toggle()
      } label: {
        HStack(spacing: .ui(12)) {
          SelectionMark(selected: checked)
          Text(choice.label)
            .nyxTextStyle(ComponentTextStyles.infoModalSecondary)
            .foregroundStyle(theme.colors.content)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityAddTraits(checked ? [.isButton, .isSelected] : .isButton)
      if checked {
        Text(choice.note)
          .nyxTextStyle(ComponentTextStyles.alsoDeleteNote)
          .foregroundStyle(theme.colors.contentHint)
          .multilineTextAlignment(.leading)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }
}

/// What a delete for everyone of a whistle says when its organisation could not be asked: nothing
/// was deleted anywhere, and the person tries again, deletes on this phone only, or cancels.
public struct UnreachableDeleteModal: View {
  let name: String
  let onTryAgain: () -> Void
  let onThisPhoneOnly: () -> Void
  let onDismiss: () -> Void

  public init(
    name: String, onTryAgain: @escaping () -> Void, onThisPhoneOnly: @escaping () -> Void,
    onDismiss: @escaping () -> Void
  ) {
    self.name = name
    self.onTryAgain = onTryAgain
    self.onThisPhoneOnly = onThisPhoneOnly
    self.onDismiss = onDismiss
  }

  public var body: some View {
    DeleteConfirmationModal(
      isVisible: true,
      itemType: .chat,
      message: "\(L10n.string(.deleteUnreachableTitle, name))\n\n"
        + L10n.string(.deleteUnreachableMessage),
      confirmLabel: L10n.string(.deleteUnreachableRetry),
      secondaryLabel: L10n.string(.deleteUnreachablePhoneOnly),
      onSecondary: onThisPhoneOnly,
      onDeleteConfirmed: { _ in onTryAgain() },
      onDismiss: onDismiss)
  }
}

#Preview("DeleteConfirmationModal") {
  ZStack {
    NyxPalette.dark.background.color.ignoresSafeArea()
    DeleteConfirmationModal(
      isVisible: true,
      itemType: .activeGroup,
      onDeleteConfirmed: { _ in },
      onDismiss: {}
    )
  }
  .nyxTheme()
}

/// The wait of a delete that asks an organisation to erase a thread, which can take up to a
/// minute: a spinner over a scrim that takes the taps, so the screen cannot be left half-done.
public struct DeleteProgressOverlay: View {
  @Environment(\.nyxTheme) private var theme

  public init() {}

  public var body: some View {
    ZStack {
      theme.colors.scrim.color.ignoresSafeArea()
      ProgressView()
        .controlSize(.large)
        .tint(theme.colors.content.color)
        .accessibilityLabel(L10n.string(.settingsLoading))
    }
    .contentShape(Rectangle())
    .accessibilityAddTraits(.isModal)
  }
}
