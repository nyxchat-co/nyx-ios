import NyxDesignSystem
import NyxL10n
import SwiftUI

/// Settings, About, Licences: the notices of the third-party code the app ships, as headings,
/// tables, lists and licence texts that scroll and can be selected. The lazy stack draws each
/// block (`LicenceBlocks`) as it scrolls into view.
public struct LicencesScreen: View {
  private let blocks: [LicenceBlock]
  private let onBack: () -> Void

  @Environment(\.nyxTheme) private var theme

  public init(blocks: [LicenceBlock], onBack: @escaping () -> Void) {
    self.blocks = blocks
    self.onBack = onBack
  }

  public var body: some View {
    BackupScaffold(title: L10n.string(.settingsAboutLicences), onBack: onBack) {
      LazyVStack(alignment: .leading, spacing: 0) {
        blockView(.paragraph(L10n.string(.licencesIntro)))
        ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
          blockView(block)
        }
      }
      .foregroundStyle(theme.colorScheme.onBackground)
      .textSelection(.enabled)
    }
  }

  @ViewBuilder
  private func blockView(_ block: LicenceBlock) -> some View {
    switch block {
    case .heading(let level, let text):
      inline(Self.localized(text, LicenceBlocks.headingKey), style: Self.headingStyle(level))
        .padding(.top, NyxDimensions.sectionGap)
        .padding(.bottom, NyxDimensions.textGap)
    case .tableRow(let cells, let isHeader):
      tableRow(cells, isHeader: isHeader)
    case .listItem(let text):
      HStack(alignment: .firstTextBaseline, spacing: NyxDimensions.spacingSmall) {
        Text(verbatim: "\u{2022}").settingsTextStyle(NyxTypography.bodySmall)
        inline(text, style: NyxTypography.bodySmall)
      }
      .padding(.bottom, NyxDimensions.textGapTight)
    case .code(let text):
      ScrollView(.horizontal, showsIndicators: false) {
        Text(verbatim: text)
          .nyxMonospacedFont(
            size: NyxTypography.bodySmall.fontSize,
            relativeTo: NyxTypography.bodySmall.dynamicTypeStyle
          )
          .foregroundStyle(theme.colorScheme.onSurface)
          .fixedSize(horizontal: true, vertical: false)
          .padding(NyxDimensions.spacingSmall)
      }
      .background(theme.colorScheme.surfaceVariant.color)
      .clipShape(RoundedRectangle(cornerRadius: NyxDimensions.cornerRadiusMedium))
      .padding(.bottom, NyxDimensions.textGap)
    case .paragraph(let text):
      inline(text, style: NyxTypography.bodySmall)
        .padding(.bottom, NyxDimensions.paragraphGap)
    }
  }

  private func tableRow(_ row: [String], isHeader: Bool) -> some View {
    let cells = isHeader ? row.map { Self.localized($0, LicenceBlocks.columnKey) } : row
    let cell = { (index: Int) in cells.indices.contains(index) ? cells[index] : "" }
    let color =
      isHeader ? theme.colorScheme.onSurfaceVariant : theme.colorScheme.onBackground
    return VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: NyxDimensions.textGapTight) {
        HStack(alignment: .top, spacing: NyxDimensions.spacingSmall) {
          inline(cell(0), style: NyxTypography.bodySmall)
            .frame(maxWidth: .infinity, alignment: .leading)
          inline(cell(1), style: NyxTypography.bodySmall)
            .frame(width: Self.versionWidth, alignment: .leading)
          inline(cell(2), style: NyxTypography.bodySmall)
            .frame(width: Self.licenceWidth, alignment: .leading)
        }
        if cells.count > 3, !cell(3).isEmpty {
          inline(cell(3), style: NyxTypography.bodySmall)
            .foregroundStyle(theme.colorScheme.onSurfaceVariant)
        }
      }
      .foregroundStyle(color)
      .padding(.vertical, NyxDimensions.spacingXSmall)
      Rectangle()
        .fill(theme.colorScheme.onSurface.copy(alpha: SettingsDefaults.dividerAlpha))
        .frame(height: NyxDimensions.borderWidthThin)
        .accessibilityHidden(true)
    }
  }

  private func inline(_ text: String, style: NyxTextStyle) -> some View {
    Text(Self.attributed(text, linkColor: theme.colorScheme.primary.color))
      .settingsTextStyle(style)
      .frame(maxWidth: .infinity, alignment: .leading)
  }

  private static func localized(_ text: String, _ key: (String) -> L10nKey?) -> String {
    key(text).map { L10n.string($0) } ?? text
  }

  private static let versionWidth: CGFloat = .ui(64)
  private static let licenceWidth: CGFloat = .ui(96)

  private static func headingStyle(_ level: Int) -> NyxTextStyle {
    switch level {
    case 1: NyxTypography.titleLarge
    case 2: NyxTypography.titleMedium
    default: NyxTypography.titleSmall
    }
  }

  /// `**bold**`, `` `code` `` and links of a block's text; text without any of them stays plain.
  static func attributed(_ text: String, linkColor: Color) -> AttributedString {
    guard text.contains(where: { "*`[<\\".contains($0) }),
      var result = try? AttributedString(
        markdown: text,
        options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
    else { return AttributedString(text) }
    for run in Array(result.runs) {
      if run.inlinePresentationIntent?.contains(.code) == true {
        result[run.range].font = .system(
          size: NyxTypography.bodySmall.fontSize, design: .monospaced)
      }
      if run.link != nil { result[run.range].foregroundColor = linkColor }
    }
    return result
  }
}
