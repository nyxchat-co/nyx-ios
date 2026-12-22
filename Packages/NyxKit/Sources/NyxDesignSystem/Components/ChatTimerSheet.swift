import NyxL10n
import NyxProtocol
import SwiftUI

/// The disappearing-messages choice of a chat: Off and each of `ChatTimerCodec.choices`, the
/// current one marked. A tap on a choice sends it to `onChoose`, which closes the sheet.
///
/// `currentSecs` is the chat's timer now, 0 for off; a value outside the choices, such as a peer's
/// 30 seconds, marks none.
public struct ChatTimerSheet: View {
  @Environment(\.nyxTheme) private var theme
  /// A radio button's circle, in points.
  static let radioSize: CGFloat = .ui(20)

  let currentSecs: Int
  let title: String
  let explainer: String
  let onChoose: (Int) -> Void
  let onDismiss: () -> Void

  /// `title` and `explainer` say what the choice does, which depends on where the sheet is opened
  /// from: a chat's own timer, or the default for new chats.
  public init(
    currentSecs: Int, title: String = L10n.string(.chatMenuActionDisappearing),
    explainer: String = L10n.string(.chatTimerExplainer),
    onChoose: @escaping (Int) -> Void, onDismiss: @escaping () -> Void
  ) {
    self.currentSecs = currentSecs
    self.title = title
    self.explainer = explainer
    self.onChoose = onChoose
    self.onDismiss = onDismiss
  }

  /// The words of a choice: "Off", or its duration.
  public static func label(_ secs: Int) -> String {
    secs == 0 ? L10n.string(.chatTimerOptionOff) : duration(secs)
  }

  /// `secs` as the largest whole unit that holds it exactly, such as "1 day" or "90 seconds",
  /// formatted for `locale`.
  public static func duration(_ secs: Int, locale: Locale = L10n.locale) -> String {
    let unit: Duration.UnitsFormatStyle.Unit =
      if secs % week == 0 {
        .weeks
      } else if secs % day == 0 {
        .days
      } else if secs % hour == 0 {
        .hours
      } else if secs % minute == 0 {
        .minutes
      } else {
        .seconds
      }
    return Duration.seconds(secs)
      .formatted(.units(allowed: [unit], width: .wide).locale(locale))
  }

  private static let minute = 60
  private static let hour = 3_600
  private static let day = 86_400
  private static let week = 604_800

  public var body: some View {
    BottomSheetModal(title: title, onDismiss: onDismiss) {
      VStack(alignment: .leading, spacing: 0) {
        Text(explainer)
          .nyxTextStyle(NyxTypography.bodySmall)
          .foregroundStyle(theme.colors.contentSecondary)
          .padding(.horizontal, .ui(8))
          .padding(.bottom, NyxDimensions.textGap)

        VStack(spacing: 0) {
          ForEach(ChatTimerCodec.choices, id: \.self) { secs in
            ChatTimerOption(
              label: Self.label(secs), isSelected: secs == currentSecs, onClick: { onChoose(secs) })
          }
        }
        // Android's `selectableGroup()`: the rows are one group of choices, named by the sheet's
        // title
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
      }
    }
  }
}

/// One choice of `ChatTimerSheet` and of `PinDurationSheet`: a radio button and its label, the whole row the control.
public struct ChatTimerOption: View {
  @Environment(\.nyxTheme) private var theme
  let label: String
  let isSelected: Bool
  let onClick: () -> Void

  public init(label: String, isSelected: Bool, onClick: @escaping () -> Void) {
    self.label = label
    self.isSelected = isSelected
    self.onClick = onClick
  }

  public var body: some View {
    Button(action: onClick) {
      HStack(spacing: .ui(20)) {
        RadioMark(isSelected: isSelected)
        Text(label)
          .nyxTextStyle(NyxTypography.titleMedium)
          .foregroundStyle(theme.colors.content)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, .ui(20))
      .frame(maxWidth: .infinity, minHeight: NyxDimensions.minTouchTarget)
      .contentShape(Rectangle())
    }
    .buttonStyle(NyxPressStyle())
    // Android's `selectable(role = Role.RadioButton)`: the chosen row has the selected trait
    .accessibilityAddTraits(isSelected ? [.isSelected] : [])
  }
}

/// A radio button's circle, drawn only: the row is the control, as Android passes `onClick = null`
/// to its `RadioButton`.
private struct RadioMark: View {
  @Environment(\.nyxTheme) private var theme
  let isSelected: Bool

  var body: some View {
    Circle()
      .strokeBorder(
        theme.colors.content.copy(alpha: isSelected ? 1 : 0.6).color, lineWidth: 2
      )
      .overlay {
        if isSelected {
          Circle().fill(theme.colors.content.color).padding(.ui(5))
        }
      }
      .frame(width: ChatTimerSheet.radioSize, height: ChatTimerSheet.radioSize)
      .accessibilityHidden(true)
  }
}

#Preview("ChatTimerSheet") {
  ZStack {
    NyxPalette.dark.background.color.ignoresSafeArea()
    ChatTimerSheet(currentSecs: 3_600, onChoose: { _ in }, onDismiss: {})
  }
  .nyxTheme()
}
