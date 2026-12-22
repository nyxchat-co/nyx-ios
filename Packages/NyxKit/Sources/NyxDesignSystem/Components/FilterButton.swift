import NyxDomain
import NyxL10n
import SwiftUI

/// A chat list filter: a `GlassButton` without an icon while selected, a pill
/// of white at 0.1 with text at 0.75 otherwise. Both take the same room, the unselected pill sitting
/// 4 points inside where the glass ring of the selected one is. The caller passes the filter's
/// name, `filter_all`, `filter_messages`, `filter_groups` or `filter_unread` on the Chats tab.
///
/// A filter is as wide as its name on one line, whatever room its row offers (`fixedSize`): a row
/// that is too narrow for its filters scrolls (`FilterRow`) rather than wrapping or cutting a
/// name, which the longer names of other languages would otherwise be.
///
/// VoiceOver reads a selected filter as selected, which Android does not say.
public struct FilterButton: View {
  @Environment(\.nyxTheme) private var theme
  let text: String
  let isSelected: Bool
  let action: () -> Void

  public init(_ text: String, isSelected: Bool, action: @escaping () -> Void) {
    self.text = text
    self.isSelected = isSelected
    self.action = action
  }

  public var body: some View {
    chip
      .lineLimit(1)
      .fixedSize(horizontal: true, vertical: false)
  }

  @ViewBuilder private var chip: some View {
    if isSelected {
      GlassButton(
        text,
        size: .chip,
        icon: nil,
        action: action
      )
      .accessibilityAddTraits(.isSelected)
    } else {
      // The clickable sits after the background, so its ripple is the pill's rectangle.
      Button(action: action) {
        Text(text)
          .nyxTextStyle(ComponentTextStyles.filterUnselected)
          .foregroundStyle(theme.colors.contentSecondary)
          .padding(.horizontal, ButtonSize.chip.horizontalPadding)
          .padding(.vertical, ButtonSize.chip.verticalPadding)
          .grayFill(in: Capsule(), tone: .muted)
          .contentShape(Rectangle().inset(by: -ButtonSize.chip.hitSlop))
      }
      .buttonStyle(NyxPressStyle())
      .padding(NyxDimensions.buttonRingInset)
    }
  }
}

/// A row of filters that keeps each at the width of its name, closes the gap between them when they
/// do not fit, and scrolls sideways when they still do not, starting at the leading edge.
/// `spacing` is the gap between two filters and `horizontalPadding` the room before the first and
/// after the last.
public struct FilterRow<Content: View>: View {
  let spacing: CGFloat
  let horizontalPadding: CGFloat
  @ViewBuilder let content: () -> Content

  public init(
    spacing: CGFloat, horizontalPadding: CGFloat, @ViewBuilder content: @escaping () -> Content
  ) {
    self.spacing = spacing
    self.horizontalPadding = horizontalPadding
    self.content = content
  }

  public var body: some View {
    // The gap closes before the row scrolls, so a longer name of another language still fits
    ViewThatFits(in: .horizontal) {
      row(spacing: spacing)
      row(spacing: Self.tightSpacing)
      ScrollView(.horizontal, showsIndicators: false) {
        row(spacing: spacing)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  /// The gap between two filters when the row is too narrow for the usual one.
  static var tightSpacing: CGFloat { 4 }

  private func row(spacing: CGFloat) -> some View {
    HStack(spacing: spacing) {
      content()
    }
    .padding(.horizontal, horizontalPadding)
  }
}

extension FilterButton {
  /// The button of a chat list filter, labelled with its name: Android's
  /// `FilterButton(filter, isSelected, onClick)`, which hands the filter back.
  public init(filter: ChatFilter, isSelected: Bool, onClick: @escaping (ChatFilter) -> Void) {
    self.init(L10n.string(Self.labelKey(filter)), isSelected: isSelected) { onClick(filter) }
  }

  /// The key of a filter's name: `getFilterDisplayNameRes`.
  static func labelKey(_ filter: ChatFilter) -> L10nKey {
    switch filter {
    case .all: return .filterAll
    case .messages: return .filterMessages
    case .groups: return .filterGroups
    case .unread: return .filterUnread
    }
  }
}

#Preview("FilterButton") {
  HStack(spacing: 0) {
    FilterButton(L10n.string(.filterAll), isSelected: true) {}
    FilterButton(L10n.string(.filterMessages), isSelected: false) {}
    FilterButton(L10n.string(.filterGroups), isSelected: false) {}
  }
  .frame(maxWidth: .infinity, maxHeight: .infinity)
  .background(NyxPalette.dark.background)
  .nyxTheme()
}
