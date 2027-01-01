import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// The texts of a group confirmation: its question, what answering does, and its two answers.
public struct GroupConfirmationTexts: Hashable {
  public var title: String
  public var body: String
  /// Nil where there is one answer.
  public var cancel: String?
  public var confirm: String

  public init(title: String, body: String, cancel: String?, confirm: String) {
    self.title = title
    self.body = body
    self.cancel = cancel
    self.confirm = confirm
  }

  /// `LeaveGroupConfirmationContent`: "Leave this group?", Cancel and Leave. The admin on a linked
  /// device is told to leave on the main one, and offered nothing but closing.
  static func leaveGroup(asAdmin: LeaveAsAdmin?) -> GroupConfirmationTexts {
    let onMainDevice = asAdmin == .onMainDevice
    return GroupConfirmationTexts(
      title: L10n.string(.groupLeaveConfirmTitle),
      body: L10n.string(onMainDevice ? .groupLeaveOnMain : .groupLeaveConfirmBody),
      cancel: onMainDevice ? nil : L10n.string(.groupLeaveConfirmCancel),
      confirm: L10n.string(onMainDevice ? .buttonClose : .groupLeaveConfirmConfirm))
  }

  /// "Show your IP address?", Cancel and Call anyway: the call's media leaves Tor, for this call only.
  public static var callIp: GroupConfirmationTexts {
    GroupConfirmationTexts(
      title: L10n.string(.callIpTitle), body: L10n.string(.callIpMessage),
      cancel: L10n.string(.torForAllCancel), confirm: L10n.string(.callIpAnyway))
  }

  /// The same sheet for the person who answers: Cancel and Answer anyway.
  public static var callIpAnswer: GroupConfirmationTexts {
    GroupConfirmationTexts(
      title: L10n.string(.callIpTitle), body: L10n.string(.callIpMessage),
      cancel: L10n.string(.torForAllCancel), confirm: L10n.string(.callIpAnswer))
  }

  /// "Block <name>?", Cancel and Block.
  public static func blockContact(_ name: String) -> GroupConfirmationTexts {
    GroupConfirmationTexts(
      title: L10n.string(.chatBlockTitle, name),
      body: L10n.string(.chatBlockMessage),
      cancel: L10n.string(.buttonCancel),
      confirm: L10n.string(.chatMenuBlock))
  }

  /// `RemoveGroupMemberConfirmationContent`: "Remove <name>?", Cancel and Remove. With
  /// `missesSomeone`, an admin who was handed the group is told that a member on an old version may
  /// not learn of the removal.
  static func removeMember(_ memberName: String, missesSomeone: Bool = false)
    -> GroupConfirmationTexts
  {
    let body = L10n.string(.groupRemoveConfirmBody)
    return GroupConfirmationTexts(
      title: L10n.string(.groupRemoveConfirmTitle, memberName),
      body: missesSomeone
        ? "\(body)\n\n\(L10n.string(.groupRemoveConfirmOldMembers))" : body,
      cancel: L10n.string(.groupRemoveConfirmCancel),
      confirm: L10n.string(.groupRemoveConfirmConfirm))
  }
}

/// The window of a group confirmation, as `LeaveGroupConfirmationModal.kt` and
/// `RemoveGroupMemberConfirmationModal.kt` draw theirs: the glass `BottomSheetModal` the other
/// confirmations use, titled by the question, whose scrim tap and escape gesture dismiss. The
/// quieter Cancel sits on the left of the answer.
public struct GroupConfirmationModal: View {
  /// `WhistleDefaults.SCRIM_ALPHA`.
  static let scrimAlpha: Float = 0.5
  /// `WhistleDefaults.BORDER_ALPHA`.
  static let borderAlpha: Float = 0.15
  /// `WhistleDefaults.SECONDARY_ALPHA`.
  static let secondaryAlpha: Float = 0.75

  let texts: GroupConfirmationTexts
  /// Who takes over, asked of a group's admin under the text.
  let successors: SuccessorChoice?
  let onSuccessorChosen: (String) -> Void
  let onConfirm: () -> Void
  let onDismiss: () -> Void

  @Environment(\.nyxTheme) private var theme

  public init(
    texts: GroupConfirmationTexts, successors: SuccessorChoice? = nil,
    onSuccessorChosen: @escaping (String) -> Void = { _ in }, onConfirm: @escaping () -> Void,
    onDismiss: @escaping () -> Void
  ) {
    self.successors = successors
    self.onSuccessorChosen = onSuccessorChosen
    self.texts = texts
    self.onConfirm = onConfirm
    self.onDismiss = onDismiss
  }

  public var body: some View {
    BottomSheetModal(title: texts.title, onDismiss: onDismiss) {
      VStack(alignment: .leading, spacing: NyxDimensions.sectionGap) {
        if !texts.body.isEmpty {
          Text(texts.body)
            .nyxTextStyle(NyxTypography.bodyMedium)
            .foregroundStyle(theme.colorScheme.onSurface.copy(alpha: Self.secondaryAlpha))
        }

        if let successors {
          SuccessorChooser(choice: successors, onChoose: onSuccessorChosen)
        }

        ModalButtons(
          primary: texts.confirm, onPrimary: onConfirm, cancel: texts.cancel, onCancel: onDismiss)
      }
      .padding(.horizontal, NyxDimensions.spacingSmall)
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(texts.title)
  }
}
