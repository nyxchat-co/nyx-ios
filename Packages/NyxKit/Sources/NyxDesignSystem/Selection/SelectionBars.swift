import NyxDomain
import NyxL10n
import SwiftUI

/// The top bar of a list in selection mode: nyx-android's `SelectionTopBar`. The close button that
/// leaves it, the number of rows selected and "Select all". The count is announced as it changes.
public struct SelectionTopBar: View {
  @Environment(\.nyxTheme) private var theme
  /// The text of the count, 20 sp in Bricolage Grotesque.
  static let countStyle = NyxTypography.ambient.merging(
    fontFamily: .bricolageGrotesque, fontWeight: .normal, fontSize: .ui(20), letterSpacing: .ui(-1))
  /// The text of "Select all", 14 sp.
  static let selectAllStyle = NyxTypography.ambient.merging(
    fontFamily: .inter, fontWeight: .normal, fontSize: .ui(14))

  let count: Int
  let onExit: () -> Void
  /// Nil where a list has no "Select all" (the messages of a chat): no button is drawn.
  let onSelectAll: (() -> Void)?

  public init(count: Int, onExit: @escaping () -> Void, onSelectAll: (() -> Void)? = nil) {
    self.count = count
    self.onExit = onExit
    self.onSelectAll = onSelectAll
  }

  public var body: some View {
    HStack(spacing: 0) {
      HStack(spacing: NyxDimensions.spacingSmall) {
        NyxIconButton(action: onExit) {
          NyxIconView(
            icon: .x,
            size: NyxDimensions.iconSizeMedium,
            label: L10n.string(.selectionExit)
          )
          .foregroundStyle(theme.colors.content)
        }
        Text(L10n.string(.selectionCount, count))
          .nyxTextStyle(Self.countStyle)
          .foregroundStyle(theme.colors.content)
          .accessibilityAddTraits(.updatesFrequently)
      }
      Spacer(minLength: 0)
      if let onSelectAll {
        Button(action: onSelectAll) {
          Text(L10n.string(.selectionSelectAll))
            .nyxTextStyle(Self.selectAllStyle)
            .foregroundStyle(theme.colors.content)
            .padding(.horizontal, NyxDimensions.spacingSmall)
            .frame(minHeight: NyxDimensions.minTouchTarget)
        }
        .buttonStyle(NyxPressStyle())
      }
    }
    .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
    .padding(.vertical, NyxDimensions.tabHeaderVerticalPaddingCompact)
    .frame(maxWidth: .infinity)
  }
}

/// The top bar of a list in selection mode whose actions sit up here: the close button and `title`
/// on the left, `trailing` on the right.
public struct SelectionTitleBar<Trailing: View>: View {
  @Environment(\.nyxTheme) private var theme

  let title: String
  let onExit: () -> Void
  let trailing: Trailing

  public init(title: String, onExit: @escaping () -> Void, @ViewBuilder trailing: () -> Trailing) {
    self.title = title
    self.onExit = onExit
    self.trailing = trailing()
  }

  public var body: some View {
    HStack(spacing: NyxDimensions.spacingSmall) {
      NyxIconButton(action: onExit) {
        NyxIconView(
          icon: .x, size: NyxDimensions.iconSizeMedium, label: L10n.string(.selectionExit)
        )
        .foregroundStyle(theme.colors.content)
      }
      Text(title)
        .nyxTextStyle(SelectionTopBar.countStyle)
        .foregroundStyle(theme.colors.content)
        .accessibilityAddTraits(.updatesFrequently)
      Spacer(minLength: 0)
      trailing
    }
    .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
    .padding(.vertical, NyxDimensions.tabHeaderVerticalPaddingCompact)
    .frame(maxWidth: .infinity)
  }
}

/// One row of icon-and-label buttons, one per action of `actions`, in the order given: nyx-android's
/// `ConversationActionBar`. It is the panel at the bottom of a list in selection mode.
public struct ConversationActionBar: View {
  @Environment(\.nyxTheme) private var theme
  /// The label under a glyph, Inter 12 sp.
  static let labelStyle = NyxTypography.ambient.merging(
    fontFamily: .inter, fontWeight: .normal, fontSize: .ui(12))

  let actions: [ConversationAction]
  let onAction: (ConversationAction) -> Void

  public init(actions: [ConversationAction], onAction: @escaping (ConversationAction) -> Void) {
    self.actions = actions
    self.onAction = onAction
  }

  public var body: some View {
    VStack(spacing: 0) {
      ScrollView(.horizontal, showsIndicators: false) {
        // spacedBy(4.dp), centred when the row is shorter than the screen
        HStack(spacing: NyxDimensions.spacingXSmall) {
          ForEach(actions, id: \.self) { action in
            button(action)
          }
        }
        .padding(.horizontal, NyxDimensions.spacingSmall)
        .padding(.vertical, NyxDimensions.spacingSmall)
        .frame(maxWidth: .infinity)
      }
      Rectangle()
        .fill(theme.colors.content.copy(alpha: SettingsDefaults.dividerAlpha).color)
        .frame(height: NyxDimensions.borderWidthThin)
    }
    .background { NavGlass(shape: NavGlass.topRounded).ignoresSafeArea(.container, edges: .bottom) }
  }

  private func button(_ action: ConversationAction) -> some View {
    let label = L10n.string(action.labelKey)
    return Button {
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

/// The row at the bottom of a list that opens its archive, with how many chats it holds.
public struct ArchivedChatsRow: View {
  @Environment(\.nyxTheme) private var theme

  let count: Int
  let onClick: () -> Void

  public init(count: Int, onClick: @escaping () -> Void) {
    self.count = count
    self.onClick = onClick
  }

  public var body: some View {
    Button(action: onClick) {
      HStack(spacing: NyxDimensions.listItemSpacing) {
        NyxIconView(icon: .archive, size: NyxDimensions.iconSizeMedium)
          .foregroundStyle(theme.colors.content)
        Text(L10n.string(.archivedRowTitle, count))
          .nyxTextStyle(HiddenChatsRow.labelStyle)
          .foregroundStyle(theme.colors.content)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
      .padding(.vertical, NyxDimensions.listItemVerticalPadding)
      .frame(maxWidth: .infinity, minHeight: NyxDimensions.minTouchTarget, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(NyxPressStyle())
    .accessibilityAddTraits(.isButton)
  }
}

/// The row the right secret code shows above a search's results: it opens the hidden chats.
/// Nyx-android's `HiddenChatsRow`.
public struct HiddenChatsRow: View {
  @Environment(\.nyxTheme) private var theme
  /// The label, Inter 16 sp, medium.
  static let labelStyle = NyxTypography.ambient.merging(
    fontFamily: .inter, fontWeight: .medium, fontSize: .ui(16))

  let onClick: () -> Void

  public init(onClick: @escaping () -> Void) {
    self.onClick = onClick
  }

  public var body: some View {
    Button(action: onClick) {
      HStack(spacing: NyxDimensions.listItemSpacing) {
        NyxIconView(icon: .eyeOff, size: NyxDimensions.iconSizeMedium)
          .foregroundStyle(theme.colors.content)
        Text(L10n.string(.hiddenChatsRow))
          .nyxTextStyle(Self.labelStyle)
          .foregroundStyle(theme.colors.content)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
      .padding(.vertical, NyxDimensions.listItemVerticalPadding)
      .frame(maxWidth: .infinity, minHeight: NyxDimensions.minTouchTarget, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(NyxPressStyle())
    .accessibilityAddTraits(.isButton)
  }
}
