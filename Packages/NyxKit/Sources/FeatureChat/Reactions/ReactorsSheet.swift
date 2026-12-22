import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// One line of `ReactorsSheet`: who reacted, and with what. `name` is already resolved ("You" for
/// our own, which `own` marks).
struct ReactorLine: Hashable, CustomStringConvertible {
  let name: String
  let emoji: String
  var own = false

  // A line names a person in a chat, which a log must not
  var description: String { "ReactorLine(redacted)" }
}

/// A tab of `ReactorsSheet`: every reactor, or those of one emoji.
struct ReactorTab: Hashable {
  /// The emoji of the tab, nil for the first tab, which lists them all.
  let emoji: String?
  let count: Int
}

/// The tabs of the reactors sheet: "All" first, then one for each emoji, most held first and among
/// equals in the order they were first used, as in the row under the bubble. `lines` run in the
/// order the reactors reacted.
func reactorTabs(of lines: [ReactorLine]) -> [ReactorTab] {
  var order: [CodeUnitKey] = []
  var counts: [CodeUnitKey: Int] = [:]
  for line in lines {
    let key = CodeUnitKey(line.emoji)
    if counts[key] == nil { order.append(key) }
    counts[key, default: 0] += 1
  }
  let perEmoji = order.enumerated()
    .sorted { (counts[$1.element] ?? 0, $0.offset) < (counts[$0.element] ?? 0, $1.offset) }
    .map { ReactorTab(emoji: $0.element.text, count: counts[$0.element] ?? 0) }
  return [ReactorTab(emoji: nil, count: lines.count)] + perEmoji
}

/// The lines of `lines` that `tab` lists.
func reactorLines(_ lines: [ReactorLine], in tab: ReactorTab) -> [ReactorLine] {
  guard let emoji = tab.emoji else { return lines }
  return lines.filter { CodeUnitKey($0.emoji) == CodeUnitKey(emoji) }
}

/// Who reacted to a message with what, for a group: a tab for all of them and one for each
/// emoji, with its count, over a line for each reactor in the order they reacted. A tap on our own
/// line takes our reaction back. A chat of two has no such sheet, as it is obvious. It opens on
/// the tab of `initialEmoji`, or on "All".
struct ReactorsSheet: View {
  let lines: [ReactorLine]
  var initialEmoji: String?
  let onRemoveOwn: (String) -> Void
  let onDismiss: () -> Void

  @Environment(\.nyxTheme) private var theme
  @State private var selected: String?
  @State private var picked = false

  var body: some View {
    let tabs = reactorTabs(of: lines)
    let current = tabs.first { $0.emoji == shownEmoji(tabs) } ?? tabs[0]
    BottomSheetModal(title: L10n.string(.messageReactorsTitle), onDismiss: onDismiss) {
      VStack(alignment: .leading, spacing: 0) {
        tabBar(tabs, current: current)
        ForEach(Array(reactorLines(lines, in: current).enumerated()), id: \.offset) { _, line in
          row(line)
        }
      }
    }
  }

  /// The emoji of the open tab: the one picked, else the one the sheet was opened on, else "All";
  /// "All" again if that emoji's last reaction is gone.
  private func shownEmoji(_ tabs: [ReactorTab]) -> String? {
    let wanted = picked ? selected : initialEmoji
    return tabs.contains { $0.emoji == wanted } ? wanted : nil
  }

  private func tabBar(_ tabs: [ReactorTab], current: ReactorTab) -> some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: .ui(8)) {
        ForEach(tabs, id: \.emoji) { tab in
          tabLabel(tab, isSelected: tab == current)
            .contentShape(Rectangle())
            .onTapGesture {
              selected = tab.emoji
              picked = true
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(tabAccessibilityLabel(tab))
            .accessibilityAddTraits(tab == current ? [.isButton, .isSelected] : .isButton)
        }
      }
      .padding(.horizontal, .ui(20))
    }
  }

  private func tabLabel(_ tab: ReactorTab, isSelected: Bool) -> some View {
    HStack(spacing: .ui(4)) {
      if let emoji = tab.emoji {
        Text(emoji).emojiFont(size: NyxDimensions.reactionChipEmojiSize * 1.5).lineLimit(1)
      } else {
        Text(L10n.string(.reactorsTabAll)).nyxTextStyle(NyxTypography.bodyLarge)
      }
      Text(String(tab.count)).nyxTextStyle(NyxTypography.bodyLarge)
    }
    .foregroundStyle(isSelected ? theme.colors.onContent : theme.colors.content)
    .padding(.horizontal, .ui(12))
    .frame(minHeight: NyxDimensions.minTouchTarget)
    .background {
      if isSelected { Capsule().fill(theme.colors.content) }
    }
  }

  private func tabAccessibilityLabel(_ tab: ReactorTab) -> String {
    "\(tab.emoji ?? L10n.string(.reactorsTabAll)), \(tab.count)"
  }

  @ViewBuilder
  private func row(_ line: ReactorLine) -> some View {
    let content = HStack(spacing: .ui(20)) {
      Text(line.emoji)
        .emojiFont(size: ReactionPicker.emojiSize)
        .lineLimit(1)
      Text(line.name)
        .nyxTextStyle(NyxTypography.bodyLarge)
        .foregroundStyle(theme.colors.content)
        .lineLimit(1)
        .truncationMode(.tail)
    }
    .padding(.horizontal, .ui(20))
    .frame(maxWidth: .infinity, minHeight: NyxDimensions.minTouchTarget, alignment: .leading)
    if line.own {
      content
        .contentShape(Rectangle())
        .onTapGesture { onRemoveOwn(line.emoji) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(L10n.string(.messageReactRemove))
    } else {
      content.accessibilityElement(children: .combine)
    }
  }
}
