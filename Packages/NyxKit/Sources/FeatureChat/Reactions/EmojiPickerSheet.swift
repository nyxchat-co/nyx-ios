import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// The full emoji picker of the reaction bar's plus: a row of tabs, one per group and a recent
/// one while there is a history, over one grid that scrolls under them. A tab scrolls to its
/// section and the scroll picks the tab. A long press on an emoji with skin tones offers them in a
/// capsule above it. A pick reacts as a quick emoji does.
struct EmojiPickerSheet: View {
  let recent: [String]
  let held: String?
  let onPick: (String) -> Void
  let onDismiss: () -> Void

  @Environment(\.nyxTheme) private var theme
  @State private var selected: EmojiSection = .group(0)
  @State private var toneChoice: EmojiEntry?
  @State private var toneFrame: CGRect = .zero
  @State private var width: CGFloat = 0
  @State private var scrollTarget: EmojiSection?

  private static let columns = 8
  private static let inset: CGFloat = .ui(8)
  private static let emojiSize: CGFloat = .ui(28)
  private static let tabEmojiSize: CGFloat = .ui(22)
  private static let heightShare: CGFloat = 0.55
  private static let sheetChrome: CGFloat = .ui(88)
  private static let space = "emojiPicker"

  private var groups: [EmojiGroup] { EmojiCatalog.groups }

  private var sections: [EmojiSection] {
    (recent.isEmpty ? [] : [EmojiSection.recent]) + groups.indices.map { EmojiSection.group($0) }
  }

  var body: some View {
    BottomSheetModal(title: L10n.string(.chatReactionMore), onDismiss: onDismiss, scrolls: false) {
      VStack(spacing: NyxDimensions.spacingSmall) {
        tabs
        grid
      }
      .frame(height: UIScreen.main.bounds.height * Self.heightShare - Self.sheetChrome)
      .coordinateSpace(name: Self.space)
      .overlay { toneCapsule }
      .background {
        GeometryReader { proxy in
          Color.clear.onAppear { width = proxy.size.width }
            .onChange(of: proxy.size.width) { _, new in width = new }
        }
      }
      .onPreferenceChange(ToneFrame.self) { toneFrame = $0 }
    }
    .onChange(of: recent.isEmpty) { _, _ in
      if !sections.contains(selected) { selected = sections[0] }
    }
  }

  private var tabs: some View {
    HStack(spacing: 0) {
      ForEach(sections, id: \.self) { section in
        tab(section)
      }
    }
    .padding(.horizontal, Self.inset)
  }

  private func glyph(_ section: EmojiSection) -> String {
    switch section {
    case .recent: "🕘"
    case .group(let index): groups[index].entries[0].base
    }
  }

  private func title(_ section: EmojiSection) -> String {
    switch section {
    case .recent: L10n.string(.emojiGroupRecent)
    case .group(let index): L10n.string(groups[index].title)
    }
  }

  private func tab(_ section: EmojiSection) -> some View {
    let isSelected = selected == section
    return Button {
      toneChoice = nil
      selected = section
      scrollTarget = section
    } label: {
      Text(glyph(section))
        .emojiFont(size: Self.tabEmojiSize)
        .opacity(isSelected ? 1 : 0.4)
        .frame(maxWidth: .infinity, minHeight: NyxDimensions.minTouchTarget)
        .overlay(alignment: .bottom) {
          Capsule()
            .fill(theme.colors.content.color)
            .frame(width: .ui(20), height: .ui(2))
            .opacity(isSelected ? 1 : 0)
        }
        .contentShape(Rectangle())
    }
    .buttonStyle(NyxPressStyle())
    .accessibilityLabel(title(section))
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }

  private var grid: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(sections, id: \.self) { section in
            header(section)
            LazyVGrid(
              columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: Self.columns),
              spacing: 0
            ) {
              ForEach(entries(section), id: \.self) { cell($0) }
            }
            .padding(.horizontal, Self.inset)
          }
        }
      }
      .coordinateSpace(name: "emojiGrid")
      .onPreferenceChange(HeaderOffsets.self) { offsets in
        if let visible = visibleEmojiSection(offsets) { selected = visible }
      }
      .onChange(of: scrollTarget) { _, target in
        guard let target else { return }
        withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(target, anchor: .top) }
        scrollTarget = nil
      }
    }
  }

  private func visibleEmojiSection(_ offsets: [EmojiSection: CGFloat]) -> EmojiSection? {
    if scrollTarget != nil { return nil }
    let passed = sections.filter { (offsets[$0] ?? .infinity) <= Self.inset }
    if let last = passed.last { return last }
    guard let firstSeen = sections.first(where: { offsets[$0] != nil }),
      let index = sections.firstIndex(of: firstSeen)
    else { return nil }
    return sections[max(0, index - 1)]
  }

  private func header(_ section: EmojiSection) -> some View {
    Text(title(section))
      .nyxTextStyle(NyxTypography.bodySmall)
      .foregroundStyle(theme.colors.contentSecondary)
      .accessibilityAddTraits(.isHeader)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, Self.inset)
      .padding(.top, NyxDimensions.paragraphGap)
      .padding(.bottom, NyxDimensions.textGap)
      .background {
        GeometryReader { proxy in
          Color.clear.preference(
            key: HeaderOffsets.self,
            value: [section: proxy.frame(in: .named("emojiGrid")).minY])
        }
      }
      .id(section)
  }

  private func entries(_ section: EmojiSection) -> [EmojiEntry] {
    switch section {
    case .recent: recent.map { EmojiEntry(base: $0, variants: []) }
    case .group(let index): groups[index].entries
    }
  }

  private func cell(_ entry: EmojiEntry) -> some View {
    let isHeld = held.map { KotlinText.equals($0, entry.base) } ?? false
    return Text(entry.base)
      .emojiFont(size: Self.emojiSize)
      .frame(maxWidth: .infinity, minHeight: NyxDimensions.minTouchTarget)
      .background(
        isHeld ? theme.colors.content.copy(alpha: ReactionPicker.heldAlpha).color : .clear,
        in: Circle()
      )
      .background {
        if toneChoice == entry {
          GeometryReader { proxy in
            Color.clear.preference(
              key: ToneFrame.self, value: proxy.frame(in: .named(Self.space)))
          }
        }
      }
      .contentShape(Rectangle())
      .onTapGesture {
        toneChoice = nil
        onPick(entry.base)
      }
      .onLongPressGesture(minimumDuration: 0.35) {
        toneChoice = entry.variants.isEmpty ? nil : entry
      }
      .accessibilityElement()
      .accessibilityLabel(L10n.string(.messageReactWith, entry.base))
      .accessibilityAddTraits(.isButton)
  }

  @ViewBuilder
  private var toneCapsule: some View {
    if let toneChoice, toneFrame != .zero {
      let emoji = [toneChoice.base] + toneChoice.variants
      let capsuleWidth = CGFloat(emoji.count) * NyxDimensions.minTouchTarget
      let height = NyxDimensions.minTouchTarget
      HStack(spacing: 0) {
        ForEach(emoji, id: \.self) { tone in
          Button {
            self.toneChoice = nil
            onPick(tone)
          } label: {
            Text(tone)
              .emojiFont(size: Self.emojiSize)
              .frame(width: NyxDimensions.minTouchTarget, height: height)
              .contentShape(Rectangle())
          }
          .buttonStyle(NyxPressStyle())
          .accessibilityLabel(L10n.string(.messageReactWith, tone))
        }
      }
      .glassFill(in: Capsule())
      .position(
        x: min(max(toneFrame.midX, capsuleWidth / 2), max(width - capsuleWidth / 2, 0)),
        y: max(toneFrame.minY - height / 2, height / 2))
    }
  }
}

private enum EmojiSection: Hashable {
  case recent
  case group(Int)
}

private struct HeaderOffsets: PreferenceKey {
  static let defaultValue: [EmojiSection: CGFloat] = [:]
  static func reduce(value: inout [EmojiSection: CGFloat], nextValue: () -> [EmojiSection: CGFloat])
  {
    value.merge(nextValue()) { $1 }
  }
}

private struct ToneFrame: PreferenceKey {
  static let defaultValue: CGRect = .zero
  static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
    let next = nextValue()
    if next != .zero { value = next }
  }
}
