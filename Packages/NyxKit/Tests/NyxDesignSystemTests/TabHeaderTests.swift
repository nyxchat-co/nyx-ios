import NyxDesignSystem
import NyxTestSupport
import SwiftUI
import Testing

@MainActor
struct TabHeaderTests {
  @Test(
    "a header is large at the top, small once its difference is scrolled, and large where the list cannot scroll",
    arguments: [
      (0, 500, 0), (-40, 500, 0), (10, 500, 0.5), (20, 500, 1), (900, 500, 1), (60, 0, 0),
      (60, -200, 0), (60, 5, 0.25), (60, 0.4, 0),
    ] as [(CGFloat, CGFloat, CGFloat)])
  func size(offset: CGFloat, scrollable: CGFloat, expected: CGFloat) {
    let progress = TabHeaderSize.progress(offset: offset, scrollable: scrollable, difference: 20)
    #expect(progress == expected)
  }

  @Test("the title follows the list down and back up, and the viewport stays where it was")
  func followsTheList() throws {
    let host = TabScreenHost(SampleTab(model: SampleModel(rows: 40)))
    let large = host.titleInkHeight
    let list = try #require(host.list)
    let frame = list.frame
    let inset = list.adjustedContentInset.top

    host.scroll(to: 8)
    let between = host.titleInkHeight
    let stayed = host.scrolled
    host.scroll(to: 400)
    let small = host.titleInkHeight
    host.scroll(to: 0)

    #expect(stayed == 8)
    #expect(small < large - 6)
    #expect(between < large)
    #expect(between > small)
    #expect(host.titleInkHeight == large)
    #expect(list.frame == frame)
    #expect(list.adjustedContentInset.top == inset)
  }

  @Test("a list that does not scroll keeps the title large when it is dragged")
  func shortListStaysLarge() {
    let host = TabScreenHost(SampleTab(model: SampleModel(rows: 2)))
    let large = host.titleInkHeight
    host.scroll(to: 120)
    #expect(host.titleInkHeight == large)
  }

  @Test(
    "a selection bar takes the header's place without moving a row", arguments: [CGFloat(0), 400])
  func selectionTakesTheHeadersPlace(scrolled: CGFloat) {
    let model = SampleModel(rows: 40)
    let host = TabScreenHost(SampleTab(model: model))
    host.scroll(to: scrolled)
    let before = host.titleInkHeight
    let rows = host.firstInk(leading: 300, trailing: 390, below: 120)

    model.selecting = true
    host.settle()
    let selecting = host.firstInk(leading: 300, trailing: 390, below: 120)
    model.selecting = false
    host.settle()

    #expect(selecting == rows)
    #expect(host.titleInkHeight == before)
    #expect(host.firstInk(leading: 300, trailing: 390, below: 120) == rows)
  }

  @Test("a title too long for its line at a large text size is drawn smaller, on one line")
  func longTitleStaysOnOneLine() {
    func height(_ title: String) -> Int {
      TabScreenHost(
        SampleTab(model: SampleModel(rows: 2), title: title)
          .environment(\.dynamicTypeSize, .accessibility3)
      ).titleInkHeight
    }

    #expect(height("Settings and more settings") < height("Set"))
  }
}

@MainActor
@Observable
private final class SampleModel {
  let rows: Int
  var selecting = false

  init(rows: Int) {
    self.rows = rows
  }
}

private struct SampleTab: View {
  let model: SampleModel
  var title = "Chats"
  @Environment(\.nyxTheme) private var theme

  var body: some View {
    TabHeaderScaffold(
      title: title, titleColor: theme.colors.content, background: theme.colors.background,
      isSelecting: model.selecting
    ) {
      NyxIconButtonSpace()
    } selection: {
      SelectionTopBar(count: 1, onExit: {})
    } content: {
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(0..<model.rows, id: \.self) { row in
            Text("row \(row)")
              .frame(maxWidth: .infinity, minHeight: 60, maxHeight: 60, alignment: .trailing)
          }
        }
        .reportsTabScroll()
      }
      .underTabHeader()
    }
  }
}
