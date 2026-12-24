import NyxL10n
import SwiftUI

private struct InAppNotifierKey: EnvironmentKey {
  static let defaultValue: InAppNotifier? = nil
}

extension EnvironmentValues {
  /// The app's notifier; nil in a view shown outside the root, which then shows no notice.
  public var inAppNotifier: InAppNotifier? {
    get { self[InAppNotifierKey.self] }
    set { self[InAppNotifierKey.self] = newValue }
  }
}

/// The glass banner under the status bar for what the notifier shows, or nothing. It slides and
/// fades in, only fades with Reduce Motion on, and a swipe up or aside dismisses it.
struct NoticeLayer: View {
  let notifier: InAppNotifier

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    ZStack(alignment: .top) {
      if let shown = notifier.current {
        NoticeBanner(shown: shown, notifier: notifier)
          .id(shown.id)
          .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .animation(.easeInOut(duration: 0.25), value: notifier.current?.id)
  }
}

private struct NoticeBanner: View {
  /// How far a swipe goes before it dismisses.
  private static let swipeDistance: CGFloat = 48
  /// How far a tap may wander.
  private static let tapSlop: CGFloat = 10

  let shown: InAppNotifier.Shown
  let notifier: InAppNotifier

  @Environment(\.nyxTheme) private var theme
  @State private var drag = CGSize.zero
  @GestureState private var isTouched = false

  var body: some View {
    let notice = shown.notice
    let toneColor = notice.tone == .error ? theme.colors.errorText : theme.colors.content
    HStack(spacing: .ui(12)) {
      HStack(spacing: .ui(12)) {
        GlowCheckmark(
          contentDescription: notice.tone.spokenLabel, icon: notice.tone.glowIcon, iconSize: 14,
          containerSize: 18)
        VStack(alignment: .leading, spacing: .ui(2)) {
          Text(notice.title)
            .nyxTextStyle(NyxTypography.titleSmall)
            .foregroundStyle(toneColor)
            .lineLimit(notice.onDismiss == nil && notice.tone != .error ? 2 : nil)
          if let body = notice.body {
            Text(body)
              .nyxTextStyle(NyxTypography.bodySmall)
              .foregroundStyle(theme.colors.contentSecondary)
              .lineLimit(1)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .accessibilityElement(children: .combine)
      if let action = notice.action {
        Button {
          action.perform()
          notifier.dismiss()
        } label: {
          Text(action.label)
            .nyxTextStyle(NyxTypography.labelLarge)
            .underline()
            .foregroundStyle(theme.colors.content)
            .frame(minHeight: NyxDimensions.minTouchTarget)
            .padding(.horizontal, NyxDimensions.spacingSmall)
        }
        .buttonStyle(NyxPressStyle())
      }
    }
    .padding(.horizontal, NyxDimensions.paddingMedium)
    .padding(.vertical, NyxDimensions.paddingMedium - 4)
    .glassFill(in: RoundedRectangle(cornerRadius: NyxDimensions.modalCornerRadius))
    .frame(maxWidth: NyxDimensions.contentMaxWidth)
    .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
    .padding(.vertical, NyxDimensions.spacingSmall)
    .offset(drag)
    .opacity(fade)
    .accessibilityAction(named: L10n.string(.welcomeRestoreNoticeDismiss)) { notifier.putAway() }
    .simultaneousGesture(
      DragGesture(minimumDistance: 0)
        .updating($isTouched) { _, touched, _ in touched = true }
        .onChanged { value in
          drag = CGSize(width: value.translation.width, height: min(0, value.translation.height))
        }
        .onEnded { value in
          let travel = max(abs(value.translation.width), -value.translation.height)
          let isTap = notice.onDismiss != nil && travel < Self.tapSlop
          if isTap || travel > Self.swipeDistance {
            notifier.putAway()
          } else {
            withAnimation(.easeOut(duration: 0.2)) { drag = .zero }
          }
        }
    )
    // A gesture that is cancelled leaves `isTouched` too, so the clock never stays held
    .onChange(of: isTouched) { _, touched in
      if touched { notifier.hold() } else { notifier.release() }
    }
  }

  /// The banner thins out as it is dragged away, to half at most.
  private var fade: Double {
    let travel = max(abs(drag.width), -drag.height)
    return 1 - Double(min(0.5, travel / (2 * Self.swipeDistance)))
  }
}

extension NoticeTone {
  /// The mark in the banner's glass ring: a check, an info circle, or an exclamation mark for an error.
  var glowIcon: NyxIcon {
    switch self {
    case .success: .check
    case .info: .infoCircle
    case .error: .exclamationMark
    }
  }
  /// What VoiceOver says before the text of an error, whose colour and mark it cannot show.
  var spokenLabel: String? { self == .error ? L10n.string(.contentDescError) : nil }
}
