import NyxTestSupport
import SwiftUI
import Testing

@testable import NyxDesignSystem

/// `ScrollingScreenColumn`: nyx-android's `ScrollingScreenColumn` behaviour of the landscape
/// layout tests, read from the frames of a laid-out view.
@MainActor
struct ScrollingScreenColumnTests {
  private static let landscape = CGSize(width: 852, height: 393)

  private static func column(rows: Int, recorder: FrameRecorder) -> some View {
    ScrollingScreenColumn(alignment: .center) {
      Color.clear.frame(height: 60).reportsFrame("first", to: recorder)
      ForEach(0..<rows, id: \.self) { _ in Color.clear.frame(height: 100) }
      Spacer(minLength: 0)
      Color.clear.frame(height: 48).reportsFrame("last", to: recorder)
    }
  }

  @Test("should push the last part to the bottom while the content fits")
  func spacerTakesTheFreeRoom() {
    let recorder = FrameRecorder()

    let scrolls = LayoutHost.layOut(Self.column(rows: 1, recorder: recorder), size: Self.landscape)

    #expect(recorder.frames["last"]?.maxY == Self.landscape.height)
    #expect(scrolls.allSatisfy { $0.height <= Self.landscape.height + 0.5 })
  }

  @Test("should scroll to a last part that is taller than the screen")
  func scrollsWhenTaller() throws {
    let recorder = FrameRecorder()

    let scrolls = LayoutHost.layOut(Self.column(rows: 4, recorder: recorder), size: Self.landscape)

    let last = try #require(recorder.frames["last"])
    #expect(last.maxY > Self.landscape.height)
    #expect(try #require(scrolls.first).height >= last.maxY - 0.5)
  }

  @Test("should run at most the content width wide, centred")
  func capsTheWidth() throws {
    let recorder = FrameRecorder()
    let wide = ScrollingScreenColumn(alignment: .center) {
      Color.clear.frame(maxWidth: .infinity, minHeight: 20).reportsFrame("row", to: recorder)
    }

    LayoutHost.layOut(wide, size: Self.landscape)

    let row = try #require(recorder.frames["row"])
    #expect(abs(row.width - NyxDimensions.contentMaxWidth) < 0.001)
    #expect(abs(row.midX - Self.landscape.width / 2) < 0.001)
  }
}
