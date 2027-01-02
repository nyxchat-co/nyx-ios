import NyxDesignSystem
import NyxL10n
import SwiftUI

extension MessageAction {
  fileprivate var labelKey: L10nKey {
    switch self {
    case .copy: .messageActionCopy
    case .selectText: .messageActionSelectText
    case .edit: .messageActionEdit
    case .forward: .messageActionForward
    case .save: ExportMenuEntry(.save).label
    case .share: ExportMenuEntry(.share).label
    case .pin: .pinActionPin
    case .unpin: .pinActionUnpin
    case .remind: .noteReminderActionSet
    case .editReminder: .noteReminderActionEdit
    case .removeReminder: .noteReminderActionRemove
    case .delete: .chatMenuActionDelete
    }
  }

  fileprivate var icon: NyxIcon {
    switch self {
    case .copy: .copy
    case .selectText: .fileDescription
    case .edit: .pencil
    case .forward: .send
    case .save: ExportMenuEntry(.save).icon
    case .share: ExportMenuEntry(.share).icon
    case .pin: .pin
    case .unpin: .pinnedOff
    case .remind: .bell
    case .editReminder: .pencil
    case .removeReminder: .x
    case .delete: .trash
    }
  }
}

/// The panel at the bottom of the chat in selection mode: the quick reactions when `picker` is
/// given, a hairline, then one icon-and-label button for each of `actions`, in the order given. It
/// takes the composer's place.
struct MessageActionBar: View {
  @Environment(\.nyxTheme) private var theme
  /// The label under a glyph, Inter 12 sp.
  private static let labelStyle = NyxTypography.ambient.merging(
    fontFamily: .inter, fontWeight: .normal, fontSize: .ui(12))

  let picker: ReactionPicker?
  let actions: [MessageAction]
  let onAction: (MessageAction) -> Void

  var body: some View {
    VStack(spacing: 0) {
      if let picker {
        picker
        Rectangle()
          .fill(theme.colors.content.copy(alpha: SettingsDefaults.dividerAlpha).color)
          .frame(height: NyxDimensions.borderWidthThin)
      }
      actionRow
    }
    .frame(maxWidth: .infinity)
    .background { NavGlass(shape: NavGlass.topRounded).ignoresSafeArea(.container, edges: .bottom) }
  }

  private var actionRow: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      // spacedBy(4.dp), centred when the row is shorter than the screen
      HStack(spacing: NyxDimensions.spacingXSmall) {
        ForEach(actions, id: \.self) { action in
          let label = L10n.string(action.labelKey)
          Button {
            onAction(action)
          } label: {
            VStack(spacing: NyxDimensions.spacingXSmall) {
              // The label under it names the action
              NyxIconView(icon: action.icon, size: NyxDimensions.iconSizeMedium)
                .foregroundStyle(theme.colors.content)
              Text(label)
                .nyxTextStyle(Self.labelStyle)
                .foregroundStyle(theme.colors.content)
                .multilineTextAlignment(.center)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, NyxDimensions.spacingMedium)
            .padding(.vertical, NyxDimensions.spacingXSmall)
            .frame(minWidth: NyxDimensions.minTouchTarget, minHeight: NyxDimensions.minTouchTarget)
            .contentShape(Rectangle())
          }
          .buttonStyle(NyxPressStyle())
          .accessibilityLabel(label)
        }
      }
      .padding(.horizontal, NyxDimensions.spacingSmall)
      .padding(.vertical, NyxDimensions.spacingSmall)
      .frame(maxWidth: .infinity)
    }
  }
}

/// The frame a message row sits in so it can be selected.
///
/// Outside selection a long press anywhere in the row calls `onStart`, which selects this message,
/// and VoiceOver offers it as an action. The row's press runs alongside the controls inside it, so
/// a press on an attachment tile calls `onStart` twice, in either order: with nil from the row and
/// with the item's id from the tile (`EnvironmentValues.selectAttachment`).
/// In selection the row is covered by a layer that takes every tap and calls `onToggle`, so nothing
/// inside the row is operated while messages are being picked; the layer is a checkbox to
/// VoiceOver, and a selected row is tinted and carries a check in the gutter.
struct SelectableMessage<Content: View>: View {
  @Environment(\.nyxTheme) private var theme
  private static var tintAlpha: Float { 0.08 }

  let selecting: Bool
  let selected: Bool
  let onStart: @MainActor @Sendable (_ attachmentId: String?) -> Void
  let onToggle: () -> Void
  @ViewBuilder let content: Content

  var body: some View {
    let tint = selected ? theme.colors.content.copy(alpha: Self.tintAlpha).color : .clear
    // Overlays, not siblings in a stack: a stack offers a `Color` no height, so the layer would
    // be a strip across the middle of a tall row and the rest of it would stay live.
    HStack(spacing: 0) {
      if selecting {
        SelectionMark(selected: selected)
          .padding(.leading, NyxDimensions.spacingMedium)
      }
      content
        .frame(maxWidth: .infinity)
        // Set while selecting too, so a tile keeps its gesture through the press that starts it
        .environment(\.selectAttachment) { [onStart] item in onStart(item.id) }
        .environment(\.isSelectingMessages, selecting)
    }
    .overlay {
      if selecting {
        Color.clear
          .contentShape(Rectangle())
          .onTapGesture(perform: onToggle)
          .accessibilityElement()
          .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
      }
    }
    .background(tint)
    .modifier(RowLongPress(enabled: !selecting, onStart: { onStart(nil) }))
  }
}

/// A long press on the whole row, and VoiceOver's action to start selection. Always attached and
/// gated, so entering or leaving selection keeps the identity of the row and the state in it (a
/// tile's decoded picture, an album's page).
private struct RowLongPress: ViewModifier {
  let enabled: Bool
  let onStart: () -> Void

  func body(content: Content) -> some View {
    content
      .contentShape(Rectangle())
      // Simultaneous, so a drag that starts on a row still scrolls the list. A finger that moves as
      // far as a voice note's track counts as a drag is no press, so it does not select and seek
      .simultaneousGesture(
        LongPressGesture(maximumDistance: SeekTrackGesture.slop).onEnded { _ in onStart() },
        isEnabled: enabled
      )
      .accessibilityActions {
        if enabled {
          Button(L10n.string(.chatMessageSelectAction), action: onStart)
        }
      }
  }
}
