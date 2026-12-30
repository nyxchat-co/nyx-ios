import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI
import UIKit

/// The reactions on a bubble's bottom edge: at most three chips, one for each emoji, with the
/// number of people who hold it when that is more than one, and a "+N" chip for the emoji that
/// did not fit. Each is a capsule of the composer's glass, with the bubble's fill showing through
/// the half that lies on it; ours looks the same, and only VoiceOver tells it apart. A tap on a chip sets
/// that reaction as ours, replaces ours with it, or takes ours back when the chip is ours.
///
/// `onShowReactors` opens the sheet that names who reacted, with the emoji of the chip that was
/// pressed long, or nil for the sheet's first tab ("+N"); nil itself in a chat of two, where it is
/// obvious, so no chip has a long press. The chips stay on one line at their natural width, and
/// give way to "+N" before they pass `available`.
struct ReactionStrip: View {
  let strip: ReactionStripUi
  /// What the bubble under the chips is filled with; nil where a picture reaches its bottom edge.
  var bubbleFill: AnyShapeStyle?
  /// The width from the row's anchor to the screen's side margin.
  var available: CGFloat = .infinity
  let onToggle: (String) -> Void
  var onShowReactors: ((String?) -> Void)?

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let selection = selectReactionChips(strip.chips, available: available)
    HStack(spacing: ReactionChipWidth.gap) {
      ForEach(selection.chips, id: \.emojiKey) { chip in
        ReactionChip(
          chip: chip, bubbleFill: bubbleFill, onToggle: { onToggle(chip.emoji) },
          onShowReactors: onShowReactors.map { show in { show(chip.emoji) } }
        )
        .transition(reduceMotion ? .identity : .scale.combined(with: .opacity))
      }
      if selection.hidden > 0 {
        OverflowChip(hidden: selection.hidden, bubbleFill: bubbleFill) { onShowReactors?(nil) }
          .transition(reduceMotion ? .identity : .scale.combined(with: .opacity))
      }
    }
    .fixedSize(horizontal: true, vertical: false)
    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: selection)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(containerLabel(selection))
  }

  private func containerLabel(_ selection: ReactionSelection) -> String {
    var parts = selection.chips.map { "\($0.emoji) \($0.count)" }
    if selection.hidden > 0 {
      parts.append(L10n.plural(.reactionOverflowMore, count: selection.hidden))
    }
    return L10n.string(.reactionsContainer, parts.joined(separator: ", "))
  }
}

extension View {
  /// Puts the reactions on this bubble's bottom edge, the centre of their row on the edge, and
  /// reserves the half that hangs below it. The row hangs from the bubble's outer corner, the
  /// trailing one of a sent bubble and the leading one of a received one, and grows inward, so it
  /// never reaches the screen edge; it does not widen the bubble. The reserved space and the chips
  /// animate in, unless the user asks for less motion.
  func reactionsOnEdge(
    _ strip: ReactionStripUi?, sent: Bool, bubbleFill: AnyShapeStyle?,
    onToggle: @escaping (String) -> Void,
    onShowReactors: ((String?) -> Void)?
  ) -> some View {
    modifier(
      ReactionsOnEdge(
        strip: strip, sent: sent, bubbleFill: bubbleFill, onToggle: onToggle,
        onShowReactors: onShowReactors))
  }
}

private struct ReactionsOnEdge: ViewModifier {
  let strip: ReactionStripUi?
  let sent: Bool
  let bubbleFill: AnyShapeStyle?
  let onToggle: (String) -> Void
  let onShowReactors: ((String?) -> Void)?

  @Environment(\.layoutDirection) private var layoutDirection
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func body(content: Content) -> some View {
    content
      .overlay {
        if let strip {
          GeometryReader { bubble in
            ReactionStrip(
              strip: strip, bubbleFill: bubbleFill,
              available: available(from: bubble.frame(in: .global)),
              onToggle: onToggle, onShowReactors: onShowReactors
            )
            .padding(sent ? .trailing : .leading, NyxDimensions.reactionChipInset)
            .offset(y: NyxDimensions.reactionChipHeight / 2)
            .frame(
              width: bubble.size.width, height: bubble.size.height,
              alignment: sent ? .bottomTrailing : .bottomLeading)
          }
        }
      }
      .padding(.bottom, strip == nil ? 0 : NyxDimensions.reactionChipHeight / 2)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: strip == nil)
  }

  /// The room from the row's anchor to the screen's side margin, on the side the row grows toward.
  private func available(from bubble: CGRect) -> CGFloat {
    let growsRight = sent == (layoutDirection == .rightToLeft)
    let margin = NyxDimensions.reactionRowScreenMargin
    if growsRight {
      return UIScreen.main.bounds.width - (bubble.minX + NyxDimensions.reactionChipInset) - margin
    }
    return bubble.maxX - NyxDimensions.reactionChipInset - margin
  }
}

private struct ReactionChip: View {
  let chip: ReactionChipUi
  let bubbleFill: AnyShapeStyle?
  let onToggle: () -> Void
  let onShowReactors: (() -> Void)?

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    let toggleLabel =
      chip.own
      ? L10n.string(.messageReactRemove) : L10n.string(.messageReactWith, chip.emoji)
    let people = L10n.plural(
      chip.own ? .reactionChipPeopleOwn : .reactionChipPeople, count: chip.count)
    let label = L10n.string(.reactionChipLabel, chip.emoji, people)

    face
      .reactionHitArea(onTap: onToggle, onLongPress: onShowReactors)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(label)
      .accessibilityAddTraits(chip.own ? [.isButton, .isSelected] : .isButton)
      .accessibilityAction(named: toggleLabel, onToggle)
      .modifier(ReactorsAccessibilityAction(onShowReactors: onShowReactors))
  }

  @ViewBuilder
  private var face: some View {
    content(color: theme.colors.content)
      .padding(.horizontal, NyxDimensions.reactionChipPadding)
      .frame(height: NyxDimensions.reactionChipHeight)
      .reactionGlass(bubbleFill: bubbleFill)
  }

  private func content(color: NyxColor) -> some View {
    HStack(spacing: ReactionChipWidth.gap) {
      Text(chip.emoji)
        .emojiFont(size: NyxDimensions.reactionChipEmojiSize)
        .lineLimit(1)
      if chip.count > 1 {
        Text(String(chip.count))
          .nyxTextStyle(NyxTypography.bodySmall)
          .foregroundStyle(color)
      }
    }
  }
}

/// The "+N" chip: how many more emoji there are than the row shows. A tap opens the sheet.
private struct OverflowChip: View {
  let hidden: Int
  let bubbleFill: AnyShapeStyle?
  let onTap: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    Text(verbatim: "+\(hidden)")
      .nyxTextStyle(NyxTypography.bodySmall)
      .foregroundStyle(theme.colors.content)
      .lineLimit(1)
      .padding(.horizontal, NyxDimensions.reactionChipPadding)
      .frame(height: NyxDimensions.reactionChipHeight)
      .reactionGlass(bubbleFill: bubbleFill)
      .reactionHitArea(onTap: onTap, onLongPress: onTap)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(L10n.plural(.reactionOverflowMore, count: hidden))
      .accessibilityAddTraits(.isButton)
      .accessibilityAction(named: L10n.string(.messageReactorsAction), onTap)
  }
}

extension View {
  /// The composer's glass in a capsule, with the bubble's fill showing through its top half.
  fileprivate func reactionGlass(bubbleFill: AnyShapeStyle?) -> some View {
    glassFill(in: Capsule()) {
      if let bubbleFill {
        // The chip's centre line is the bubble's bottom edge: the fill fades out across it
        Rectangle()
          .fill(bubbleFill)
          .mask(
            LinearGradient(
              stops: [
                .init(color: .black, location: 1 / 3), .init(color: .clear, location: 2 / 3),
              ],
              startPoint: .top, endPoint: .bottom))
      }
    }
  }

  /// Takes taps and long presses on a strip taller than the chip, a finger's height, without
  /// the chip taking more room in the row. The gap between two chips is shared, half each.
  fileprivate func reactionHitArea(onTap: @escaping () -> Void, onLongPress: (() -> Void)?)
    -> some View
  {
    let vertical = (NyxDimensions.reactionChipHitHeight - NyxDimensions.reactionChipHeight) / 2
    let horizontal = ReactionChipWidth.gap / 2
    return
      self
      .padding(.vertical, vertical)
      .padding(.horizontal, horizontal)
      .contentShape(Rectangle())
      .onTapGesture(perform: onTap)
      .onLongPressGesture {
        onLongPress?()
      }
      .padding(.vertical, -vertical)
      .padding(.horizontal, -horizontal)
  }
}

private struct ReactorsAccessibilityAction: ViewModifier {
  let onShowReactors: (() -> Void)?

  @ViewBuilder
  func body(content: Content) -> some View {
    if let onShowReactors {
      content.accessibilityAction(named: L10n.string(.messageReactorsAction), onShowReactors)
    } else {
      content
    }
  }
}

extension ReactionChipUi {
  /// Chips are grouped by code units, so two emoji that Swift would call equal stay two chips.
  fileprivate var emojiKey: CodeUnitKey { CodeUnitKey(emoji) }
}
