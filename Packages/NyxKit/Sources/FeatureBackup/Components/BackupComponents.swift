import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI
import UIKit

/// The recovery phrase as a numbered grid, row by row so the numbers read 1, 2, 3 across:
/// nyx-android's `PhraseGrid`. A word is data the user copies onto paper, so it is never cut: the
/// grid takes the most columns, up to three, in which the widest word of this phrase still fits
/// its cell at the device's width and font size.
struct PhraseGrid: View {
  let words: [String]

  var body: some View {
    ViewThatFits(in: .horizontal) {
      grid(columns: 3)
      grid(columns: 2)
      grid(columns: 1)
    }
  }

  private func grid(columns: Int) -> some View {
    VStack(spacing: NyxDimensions.spacingSmall) {
      ForEach(Array(stride(from: 0, to: words.count, by: columns)), id: \.self) { first in
        EqualWidthRow(spacing: NyxDimensions.spacingSmall) {
          ForEach(first..<min(first + columns, words.count), id: \.self) { index in
            PhraseCell(number: index + 1, count: words.count, word: words[index])
          }
        }
      }
    }
  }
}

private struct PhraseCell: View {
  let number: Int
  let count: Int
  let word: String

  @Environment(\.nyxTheme) private var theme

  /// Material's `labelSmall`, which `Type.kt` does not override: the number beside the word.
  private static let numberStyle = NyxTextStyle(
    fontFamily: .systemDefault, fontWeight: .medium, fontSize: .ui(11), lineHeight: .ui(16),
    letterSpacing: .ui(0.5))

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: NyxDimensions.cornerRadiusLarge)
    HStack(spacing: NyxDimensions.spacingXSmall) {
      // As wide as the last number, so the cell's width does not depend on its own number
      Text(verbatim: "\(count)")
        .hidden()
        .overlay(alignment: .leading) { Text(verbatim: "\(number)") }
        .nyxTextStyleInLineBox(Self.numberStyle)
        .foregroundStyle(
          theme.colorScheme.onBackground.copy(alpha: SettingsDefaults.supportingAlpha))
      Text(word)
        .nyxTextStyleInLineBox(NyxTypography.bodyLarge)
        .foregroundStyle(theme.colorScheme.onBackground)
        .lineLimit(1)
    }
    .padding(.horizontal, NyxDimensions.paddingSmall)
    .padding(.vertical, NyxDimensions.spacingSmall)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      theme.colorScheme.onSurface.copy(alpha: SettingsDefaults.surfaceAlpha), in: shape
    )
    .overlay(
      shape.strokeBorder(
        theme.colorScheme.onSurface.copy(alpha: SettingsDefaults.borderAlpha).color,
        lineWidth: NyxDimensions.borderWidthThin)
    )
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(L10n.string(.backupPhraseWordContentDesc, number, word))
  }
}

/// A spinner with a `message` that VoiceOver announces as it changes, and optionally the amount
/// moved so far.
struct ProgressPanel: View {
  let message: String
  var bytes: Int64?

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    VStack(spacing: NyxDimensions.spacingMedium) {
      ProgressView()
        .tint(theme.colorScheme.onBackground.copy(alpha: SettingsDefaults.secondaryAlpha).color)
        .accessibilityHidden(true)

      // Only the phase message is announced; the growing byte count stays out of the live region.
      Text(message)
        .nyxTextStyleInLineBox(NyxTypography.titleMedium)
        .foregroundStyle(theme.colorScheme.onBackground)
        .multilineTextAlignment(.center)
        .liveRegion(message, .polite)

      if let bytes, bytes > 0 {
        Text(formatShortFileSize(bytes))
          .nyxTextStyleInLineBox(NyxTypography.bodyMedium)
          .foregroundStyle(
            theme.colorScheme.onBackground.copy(alpha: SettingsDefaults.secondaryAlpha))
      }
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, NyxDimensions.spacingLarge)
  }
}

/// An error line VoiceOver speaks the moment it appears.
struct ErrorLine: View {
  let text: String

  @Environment(\.nyxTheme) private var theme

  init(_ text: String) {
    self.text = text
  }

  var body: some View {
    Text(text)
      .nyxTextStyleInLineBox(NyxTypography.bodyMedium)
      .foregroundStyle(theme.colorScheme.error)
      .frame(maxWidth: .infinity, alignment: .leading)
      .liveRegion(text, .assertive)
  }
}

/// A plain line of body text over the screen's background, in the secondary opacity.
struct SecondaryText: View {
  let text: String
  var style: NyxTextStyle = NyxTypography.bodyMedium

  @Environment(\.nyxTheme) private var theme

  init(_ text: String, style: NyxTextStyle = NyxTypography.bodyMedium) {
    self.text = text
    self.style = style
  }

  var body: some View {
    Text(text)
      .nyxTextStyleInLineBox(style)
      .foregroundStyle(theme.colorScheme.onBackground.copy(alpha: SettingsDefaults.secondaryAlpha))
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// A line of body text in the foreground colour.
struct BodyText: View {
  let text: String
  var style: NyxTextStyle = NyxTypography.bodyLarge

  @Environment(\.nyxTheme) private var theme

  init(_ text: String, style: NyxTextStyle = NyxTypography.bodyLarge) {
    self.text = text
    self.style = style
  }

  var body: some View {
    Text(text)
      .nyxTextStyleInLineBox(style)
      .foregroundStyle(theme.colorScheme.onBackground)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

extension View {
  /// Keeps the screen on while `enabled`: nyx-android's `KeepScreenOn`. A transfer that dims and
  /// locks the phone would stall. The hold of `TransferForeground` sets the same system flag for
  /// the length of a job; this one covers the steps before it starts and ends with the screen.
  func keepScreenOn(_ enabled: Bool) -> some View {
    onChange(of: enabled, initial: true) { was, now in
      if now {
        UIApplication.shared.isIdleTimerDisabled = true
      } else if was {
        UIApplication.shared.isIdleTimerDisabled = false
      }
    }
    .onDisappear {
      if enabled { UIApplication.shared.isIdleTimerDisabled = false }
    }
  }
}
