import SwiftUI
import UIKit

/// The window of a Compose `Dialog` as the modals draw it: a scrim of `scrimColor` over the whole
/// screen, and `content` at the bottom on a `sheetColor` panel with its top corners rounded by
/// `modalCornerRadius`.
///
/// A tap on the scrim calls `onScrimTap` when there is one. VoiceOver keeps to the panel, as
/// TalkBack keeps to a dialog's window, and its escape gesture calls `onEscape`, the dialog's back
/// press, when there is one. The panel's fill runs on under the home indicator and the keyboard,
/// and its content stays above them. A `borderColor` draws a hairline (`borderWidthThin`) around
/// the panel's shape, as the whistle confirmations border theirs.
///
/// The panel runs at most `NyxDimensions.contentMaxWidth` wide, centred, and never taller than the
/// screen: its content scrolls when a phone turned sideways is too short for it. A `content` that
/// scrolls by itself passes `scrolls: false` and keeps its own scroll.
///
/// It draws over everything behind it, so a screen places it above its content, as Android draws
/// a `Dialog` in a window of its own.
public struct BottomDialog<Content: View>: View {
  @State private var keyboardOverlap: CGFloat = 0

  let scrimColor: NyxColor
  let sheetColor: NyxColor
  let onScrimTap: (() -> Void)?
  let onEscape: (() -> Void)?
  let borderColor: NyxColor?
  let scrolls: Bool
  let content: () -> Content

  public init(
    scrimColor: NyxColor,
    sheetColor: NyxColor,
    onScrimTap: (() -> Void)?,
    onEscape: (() -> Void)?,
    borderColor: NyxColor? = nil,
    scrolls: Bool = true,
    @ViewBuilder content: @escaping () -> Content
  ) {
    self.scrimColor = scrimColor
    self.sheetColor = sheetColor
    self.onScrimTap = onScrimTap
    self.onEscape = onEscape
    self.borderColor = borderColor
    self.scrolls = scrolls
    self.content = content
  }

  public var body: some View {
    ZStack(alignment: .bottom) {
      sheetLayers
    }
    .ignoresSafeArea(.keyboard)
    .onReceive(
      NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)
    ) { note in
      guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else {
        return
      }
      withAnimation(.easeOut(duration: 0.25)) {
        keyboardOverlap = max(0, UIScreen.main.bounds.height - frame.minY - Self.homeIndicatorInset)
      }
    }
  }

  @ViewBuilder
  private var sheetLayers: some View {
    Group {
      scrimColor.color
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture { onScrimTap?() }
        .accessibilityHidden(true)
      panel
        .padding(.bottom, keyboardOverlap)
        .frame(maxWidth: NyxDimensions.contentMaxWidth, alignment: .leading)
        .background {
          let shape = UnevenRoundedRectangle(
            topLeadingRadius: NyxDimensions.modalCornerRadius,
            topTrailingRadius: NyxDimensions.modalCornerRadius,
            style: .circular
          )
          shape
            .fill(sheetColor)
            .overlay {
              if let borderColor {
                shape.strokeBorder(borderColor.color, lineWidth: NyxDimensions.borderWidthThin)
              }
            }
            .ignoresSafeArea(.all, edges: .bottom)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityEscape(onEscape)
    }
  }
}

extension BottomDialog {
  private static var homeIndicatorInset: CGFloat {
    UIApplication.shared.connectedScenes
      .compactMap { ($0 as? UIWindowScene)?.keyWindow }
      .first?.safeAreaInsets.bottom ?? 0
  }

  @ViewBuilder
  fileprivate var panel: some View {
    if scrolls {
      ShrinkingScroll { content().frame(maxWidth: .infinity, alignment: .leading) }
    } else {
      content().frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

extension View {
  /// Calls `action` on VoiceOver's escape gesture, when there is an action: a dialog's back press,
  /// which a dialog that cannot be dismissed leaves out.
  @ViewBuilder
  public func accessibilityEscape(_ action: (() -> Void)?) -> some View {
    if let action {
      accessibilityAction(.escape, action)
    } else {
      self
    }
  }
}
