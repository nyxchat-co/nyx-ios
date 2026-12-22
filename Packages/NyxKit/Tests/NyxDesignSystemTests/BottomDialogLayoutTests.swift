import NyxTestSupport
import SwiftUI
import Testing

@testable import NyxDesignSystem

/// A dialog or sheet on a phone turned sideways: nyx-android's `LandscapeLayoutUiTest`. Its panel
/// stays inside the window and runs at most the content width, centred; what does not fit scrolls.
@MainActor
struct BottomDialogLayoutTests {
  enum Panel: CaseIterable {
    case dialog, sheet
  }

  private static let contentHeight: CGFloat = 800

  private func content(_ recorder: FrameRecorder) -> some View {
    Color.clear.frame(maxWidth: .infinity, minHeight: Self.contentHeight)
      .reportsFrame("content", to: recorder)
  }

  @Test(
    "should keep the panel in the window, at most the content width and centred, and scroll its content",
    arguments: Panel.allCases, LayoutHost.sidewaysPhones)
  func panelFitsTheWindow(panel: Panel, size: CGSize) throws {
    let recorder = FrameRecorder()
    let view: AnyView =
      switch panel {
      case .dialog:
        AnyView(
          BottomDialog(
            scrimColor: NyxColor(argb: 0xFF00_0000), sheetColor: NyxColor(argb: 0xFF20_2020),
            onScrimTap: nil, onEscape: nil
          ) { content(recorder) })
      case .sheet:
        AnyView(BottomSheetModal(title: "Title", onDismiss: {}) { content(recorder) })
      }

    let scrolls = LayoutHost.layOut(
      view.nyxTheme(), size: size, safeAreaInsets: LayoutHost.notchedLandscapeInsets)

    let frame = try #require(recorder.frames["content"])
    #expect(try #require(scrolls.first).height >= Self.contentHeight - 0.5, "\(panel) at \(size)")
    #expect(frame.minY >= -0.5, "\(panel) at \(size)")
    #expect(frame.width <= NyxDimensions.contentMaxWidth + 0.5, "\(panel) at \(size)")
    #expect(abs(frame.midX - size.width / 2) < 0.5, "\(panel) at \(size)")
  }
}
