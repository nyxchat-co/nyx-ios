import NyxTestSupport
import SwiftUI
import Testing

@testable import NyxDesignSystem

/// `PinKeypadMetrics`: the cases of nyx-android's `PinKeyboardTest`, under its names.
struct PinKeypadMetricsTests {
  private func metrics(width: CGFloat, height: CGFloat) -> PinKeypadMetrics {
    PinKeypadMetrics.fitting(maxWidth: width, maxHeight: height)
  }

  @Test("should use the full size when four rows and three columns fit")
  func fullSize() {
    let m = metrics(width: .ui(360), height: .ui(400))

    #expect(m.keySize == NyxDimensions.pinKeyMaxSize)
    #expect(m.gap == NyxDimensions.pinKeyGap)
  }

  @Test("should use the full size when the height is unbounded")
  func unboundedHeight() {
    let m = metrics(width: 360, height: .infinity)

    #expect(m.keySize == NyxDimensions.pinKeyMaxSize)
    #expect(m.gap == NyxDimensions.pinKeyGap)
  }

  @Test("should close the gaps first and keep the full key while it fits a short height")
  func shortHeightClosesGaps() {
    let m = metrics(width: .ui(360), height: .ui(342))

    #expect(m.keySize == NyxDimensions.pinKeyMaxSize)
    #expect(abs(m.gap - .ui(18)) < 1e-9)
  }

  @Test("should shrink the keys once the gaps are at their narrowest")
  func shortHeightShrinksKeys() {
    let m = metrics(width: .ui(360), height: .ui(300))

    #expect(abs(m.keySize - .ui(66)) < 1e-9)
    #expect(m.gap == PinKeypadMetrics.minGap)
  }

  @Test("should shrink to fit a narrow width")
  func narrowWidth() {
    let m = metrics(width: 220, height: 800)

    #expect(abs(m.keySize * 3 + m.gap * 2 - 220) < 0.01)
  }

  @Test("should never go below the touch target")
  func touchTargetFloor() {
    let m = metrics(width: 100, height: 100)

    #expect(m.keySize == NyxDimensions.minTouchTarget)
    #expect(m.gap > 0)
  }

  @Test("a digit is drawn in proportion to its key: 28 points on the 72 point key")
  func digitSize() {
    #expect(abs(PinKeypadMetrics.digitSize(keySize: .ui(72)) - .ui(28)) < 1e-9)
    #expect(abs(PinKeypadMetrics.digitSize(keySize: 48) - 28.0 * 48 / 72) < 1e-9)
  }
}

/// What the keypad's `Layout` and `ComposeColumn` do with the room they are given, read from the
/// frames of a laid-out view.
@MainActor
struct PinKeypadLayoutTests {
  private static func cells(_ recorder: FrameRecorder) -> some View {
    PinKeypadLayout {
      ForEach(0..<12, id: \.self) { index in
        Color.clear.reportsFrame("cell\(index)", to: recorder)
      }
    }
  }

  private static func frames(_ recorder: FrameRecorder) -> [CGRect] {
    (0..<12).compactMap { recorder.frames["cell\($0)"] }
  }

  @Test("the twelve cells are squares of one size, three to a row, the gap apart")
  func cellsAreOneSquare() {
    let recorder = FrameRecorder()
    LayoutHost.layOut(Self.cells(recorder), size: CGSize(width: 360, height: 600))
    let frames = Self.frames(recorder)

    #expect(frames.count == 12)
    #expect(frames.allSatisfy { abs($0.width - NyxDimensions.pinKeyMaxSize) < 0.001 })
    #expect(frames.allSatisfy { abs($0.width - $0.height) < 0.001 })
    #expect(abs(frames[1].minX - frames[0].maxX - NyxDimensions.pinKeyGap) < 0.001)
    #expect(abs(frames[3].minY - frames[0].maxY - NyxDimensions.pinKeyGap) < 0.001)
    #expect(frames[3].minX == frames[0].minX)
  }

  @Test("the keypad is centred in its width")
  func centred() {
    let recorder = FrameRecorder()
    LayoutHost.layOut(Self.cells(recorder), size: CGSize(width: 411, height: 600))
    let frames = Self.frames(recorder)

    let left = frames[0].minX
    let right = 411 - frames[2].maxX
    #expect(abs(left - right) < 0.5)
  }

  @Test("on a short height every key stays a circle of one size, not below the touch target")
  func shortHeightKeepsCircles() {
    let recorder = FrameRecorder()
    LayoutHost.layOut(Self.cells(recorder), size: CGSize(width: 411, height: 300))
    let frames = Self.frames(recorder)

    #expect(frames.allSatisfy { abs($0.width - $0.height) < 0.001 })
    #expect(Set(frames.map { $0.width.rounded() }).count == 1)
    #expect(frames[0].width >= NyxDimensions.minTouchTarget)
    // Past the closed gaps the keys shrink: (300 - 3 gaps of minGap) / 4 rows
    #expect(abs(frames[0].width - (300 - 3 * PinKeypadMetrics.minGap) / 4) < 0.001)
    #expect(abs(frames[3].minY - frames[0].maxY - PinKeypadMetrics.minGap) < 0.001)
  }

  @Test("a room below the touch target's keypad overflows it instead of squeezing the keys")
  func tooShortOverflows() {
    let recorder = FrameRecorder()
    LayoutHost.layOut(Self.cells(recorder), size: CGSize(width: 411, height: 100))
    let frames = Self.frames(recorder)

    let floor = NyxDimensions.minTouchTarget
    #expect(frames.allSatisfy { abs($0.width - floor) < 0.001 && abs($0.height - floor) < 0.001 })
  }

  @Test("ComposeColumn measures the keypad with the height the children above it left")
  func columnMeasuresInOrder() {
    let recorder = FrameRecorder()
    let column = ComposeColumn {
      Color.clear.frame(height: 200).reportsFrame("above", to: recorder)
      Self.cells(recorder)
    }
    let height = 200 + CGFloat.ui(360)
    LayoutHost.layOut(column, size: CGSize(width: 411, height: height))
    let frames = Self.frames(recorder)

    // The 200 above leave 360 points times the UI scale for the keypad: the keys keep their full
    // size and the gaps share what is left, (360 - 4 keys of 72) / 3 times the scale.
    let keypadBottom = frames[9].maxY
    #expect(abs(keypadBottom - height) < 0.5)
    #expect(frames[0].minY >= 200)
    #expect(abs(frames[0].width - NyxDimensions.pinKeyMaxSize) < 0.001)
    #expect(abs(frames[3].minY - frames[0].maxY - .ui(24)) < 0.001)
  }

  @Test("ComposeColumn gives weighted children the rest of the height by weight")
  func weightsShareTheRest() {
    let recorder = FrameRecorder()
    let column = ComposeColumn {
      Color.clear.frame(height: 100).reportsFrame("top", to: recorder)
      Color.clear.reportsFrame("one", to: recorder).composeWeight(1)
      Color.clear.frame(height: 50).reportsFrame("middle", to: recorder)
      Color.clear.reportsFrame("three", to: recorder).composeWeight(3)
    }
    LayoutHost.layOut(column, size: CGSize(width: 300, height: 550))

    // 550 less 150 leaves 400: 100 for weight 1, 300 for weight 3.
    #expect(recorder.frames["one"]?.height == 100)
    #expect(recorder.frames["one"]?.minY == 100)
    #expect(recorder.frames["middle"]?.minY == 200)
    #expect(recorder.frames["three"]?.height == 300)
    #expect(recorder.frames["three"]?.maxY == 550)
  }

  @Test("ComposeColumn measures a shrinking child in what the children after it leave at least")
  func shrinkingChildGivesWay() {
    let shrinking = FrameRecorder()
    LayoutHost.layOut(
      ComposeColumn {
        // A child that takes all the room it is offered.
        Color.clear.reportsFrame("above", to: shrinking).composeShrinks()
        Self.cells(shrinking)
      }, size: CGSize(width: 411, height: 560))
    let plain = FrameRecorder()
    LayoutHost.layOut(
      ComposeColumn {
        Color.clear.reportsFrame("above", to: plain)
        Self.cells(plain)
      }, size: CGSize(width: 411, height: 560))

    let smallest = PinKeypadMetrics.fitting(maxWidth: 411, maxHeight: 0).size.height
    #expect(abs((shrinking.frames["above"]?.height ?? 0) - (560 - smallest)) < 0.5)
    #expect(Self.frames(shrinking)[9].maxY <= 560.5)
    // Without it the child above takes the whole column and the keypad is pushed off it.
    #expect((plain.frames["above"]?.height ?? 0) >= 559.5)
    #expect(Self.frames(plain)[9].maxY > 560.5)
  }

  @Test("ComposeColumn's children take its width, at its leading edge")
  func childrenTakeTheWidth() {
    let recorder = FrameRecorder()
    let column = ComposeColumn {
      Color.clear.frame(height: 10).reportsFrame("wide", to: recorder)
      Color.clear.frame(width: 40, height: 10).reportsFrame("narrow", to: recorder)
    }
    LayoutHost.layOut(column, size: CGSize(width: 300, height: 100))

    #expect(recorder.frames["wide"]?.width == 300)
    #expect(recorder.frames["narrow"]?.minX == 0)
    #expect(recorder.frames["narrow"]?.width == 40)
  }
}

/// `EqualWidthRow`, `TextAutoSize` and `ShrinkingScroll`: the Compose layouts the sheets and tabs
/// port.
@MainActor
struct ComposeLayoutTests {
  @Test("a row's children share its width equally, less the spacing")
  func childWidth() {
    #expect(EqualWidthRow.childWidth(totalWidth: 272, count: 2, spacing: 12) == 130)
    #expect(EqualWidthRow.childWidth(totalWidth: 300, count: 3, spacing: 0) == 100)
    #expect(EqualWidthRow.childWidth(totalWidth: 10, count: 3, spacing: 12) == 0)
    #expect(EqualWidthRow.childWidth(totalWidth: 300, count: 0, spacing: 8) == 0)
  }

  @Test("children of different widths take equal shares of the row, centred vertically on request")
  func equalShares() {
    let recorder = FrameRecorder()
    let row = EqualWidthRow(spacing: 12, verticalAlignment: .center) {
      Color.clear.frame(width: 20, height: 30).reportsFrame("short", to: recorder)
      Color.clear.frame(width: 200, height: 50).reportsFrame("long", to: recorder)
    }
    LayoutHost.layOut(row, size: CGSize(width: 272, height: 50))

    #expect(recorder.frames["short"]?.minX == 0)
    #expect(recorder.frames["long"]?.minX == 142)
    #expect(recorder.frames["short"]?.midY == 25)
  }

  @Test("a row's children sit at the top unless the call site centres or bottoms them")
  func topAlignedByDefault() {
    for (alignment, expected): (VerticalAlignment?, CGFloat) in [
      (nil, 0), (.top, 0), (.center, 10), (.bottom, 20),
    ] {
      let recorder = FrameRecorder()
      let row =
        alignment.map { EqualWidthRow(spacing: 12, verticalAlignment: $0) }
        ?? EqualWidthRow(spacing: 12)
      LayoutHost.layOut(
        row {
          Color.clear.frame(width: 20, height: 30).reportsFrame("short", to: recorder)
          Color.clear.frame(width: 200, height: 50).reportsFrame("long", to: recorder)
        }, size: CGSize(width: 272, height: 50))

      #expect(recorder.frames["short"]?.minY == expected, "\(String(describing: alignment))")
      #expect(recorder.frames["long"]?.minY == 0)
    }
  }

  @Test("a text's smallest scale is its smallest size over its largest")
  func minimumScale() {
    let autoSize = TextAutoSize(minFontSize: 14, maxFontSize: 20, stepSize: 0.5)

    #expect(autoSize.minimumScaleFactor == 0.7)
    #expect(NyxTypography.bodyLarge.autoSized(autoSize).fontSize == 20)
  }

  @Test("a shrinking scroll is as tall as its content while the room allows, and no taller")
  func shrinksToContent() {
    let recorder = FrameRecorder()
    let scroll = ShrinkingScroll {
      Color.clear.frame(height: 120)
    }
    .reportsFrame("scroll", to: recorder)
    LayoutHost.layOut(scroll, size: CGSize(width: 300, height: 600))

    #expect(recorder.frames["scroll"]?.height == 120)
  }

  @Test("a shrinking scroll takes the room it has when its content is taller")
  func scrollsWhenShort() {
    let recorder = FrameRecorder()
    let scroll = ShrinkingScroll {
      Color.clear.frame(height: 900)
    }
    .reportsFrame("scroll", to: recorder)
    LayoutHost.layOut(scroll, size: CGSize(width: 300, height: 600))

    #expect(recorder.frames["scroll"]?.height == 600)
  }
}
