import NyxTestSupport
import Observation
import SwiftUI
import Testing
import UIKit

@testable import FeatureChat

/// A row of the test list: a block of a height of its own.
private struct BlockRow: Identifiable {
  let id: String
  let height: CGFloat

  /// Heights from 40 to 120, by the number in the id, so the rows do not line up; every
  /// `tallEvery`th row is a 320 pt block, as a picture among lines of text.
  init(_ number: Int, tallEvery: Int? = nil) {
    id = "r\(number)"
    height =
      tallEvery.map { number % $0 == 0 } == true ? 320 : CGFloat(40 + (number * 7 % 5) * 20)
  }
}

@MainActor
@Observable
private final class BlockList {
  /// Newest first, as the viewport takes its rows.
  var rows: [BlockRow]
  /// Whether the viewport holds the row read still, as it does but for a jump.
  var holdsPlace = true
  @ObservationIgnored let handle = ChatScrollHandle()
  @ObservationIgnored let settleClock: any Clock<Duration>
  @ObservationIgnored var samples: [(range: ChatListWindowing.VisibleRange?, count: Int)] = []

  init(
    _ numbers: ClosedRange<Int>, tallEvery: Int? = nil,
    settleClock: any Clock<Duration> = ContinuousClock()
  ) {
    rows = numbers.reversed().map { BlockRow($0, tallEvery: tallEvery) }
    self.settleClock = settleClock
  }

  /// `numbers` added at the oldest end.
  func prepend(_ numbers: ClosedRange<Int>) {
    rows += numbers.reversed().map { BlockRow($0) }
  }

  /// `number` added at the newest end.
  func append(_ number: Int) {
    rows.insert(BlockRow(number), at: 0)
  }

  /// `number` added at the newest end of a window that is full: the oldest row leaves it.
  func slide(to number: Int) {
    rows.removeLast()
    rows.insert(BlockRow(number), at: 0)
  }
}

private struct BlockListView: View {
  let list: BlockList

  var body: some View {
    ChatRowViewport(
      rows: list.rows, spacing: 4, verticalPadding: 20, holdsPlace: list.holdsPlace,
      handle: list.handle, settleClock: list.settleClock,
      onSample: { range, count in list.samples.append((range, count)) },
      content: { row in Color.blue.opacity(0.5).frame(height: row.height) })
  }
}

/// `ChatRowViewport` in a real window: what it measures of the rows on screen, and that older rows
/// landing above the row the user reads, or the oldest rows dropped, do not move it.
///
/// A bottom-anchored scroll view keeps its offset from the top when rows are added or dropped
/// above, so without the viewport's anchoring the rows on screen would move by what changed. The
/// tests measure the frames the rows report in the viewport's own coordinates.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct ChatRowViewportTests {
  private static let size = CGSize(width: 390, height: 700)

  private func show(_ list: BlockList) async throws -> (UIWindow, UIScrollView) {
    let host = UIHostingController(rootView: BlockListView(list: list))
    let window = UIWindow(frame: CGRect(origin: .zero, size: Self.size))
    window.rootViewController = host
    window.makeKeyAndVisible()
    try await settle()
    let scrollView = try #require(Self.scrollView(in: host.view))
    return (window, scrollView)
  }

  /// Takes the window off the screen, so a later test does not find it key.
  private static func close(_ window: UIWindow) {
    window.isHidden = true
    window.rootViewController = nil
  }

  private static func scrollView(in view: UIView) -> UIScrollView? {
    if let scrollView = view as? UIScrollView { return scrollView }
    for subview in view.subviews {
      if let found = scrollView(in: subview) { return found }
    }
    return nil
  }

  private func settle(_ seconds: Double = 0.8) async throws {
    try await Task.sleep(for: .seconds(seconds))
  }

  /// The oldest row on screen, with the top of its frame.
  private func oldestOnScreen(_ list: BlockList) throws -> (key: String, minY: CGFloat) {
    let range = try #require(list.handle.visibleRange)
    let key = list.rows[range.last].id
    return (key, try #require(list.handle.frame(of: key)).minY)
  }

  /// Shows `numbers` scrolled to the middle of the list, with the oldest row on screen read.
  private func showScrolledToTheMiddle(
    _ numbers: ClosedRange<Int>, settleClock: any Clock<Duration> = ContinuousClock()
  ) async throws -> (
    list: BlockList, window: UIWindow, scrollView: UIScrollView, read: (key: String, minY: CGFloat)
  ) {
    let list = BlockList(numbers, settleClock: settleClock)
    let (window, scrollView) = try await show(list)
    scrollView.setContentOffset(
      CGPoint(x: 0, y: scrollView.contentSize.height / 2), animated: false)
    try await settle()
    return (list, window, scrollView, try oldestOnScreen(list))
  }

  @Test("older rows landing above the row read keep it on screen where it was")
  func olderRowsKeepTheRowRead() async throws {
    let shown = try await showScrolledToTheMiddle(51...150)
    defer { Self.close(shown.window) }

    shown.list.prepend(1...100)
    try await settle(1.2)

    let after = try #require(shown.list.handle.frame(of: shown.read.key), "the row read is gone")
    #expect(after.maxY > 0 && after.minY < Self.size.height, "off screen at \(after)")
    #expect(abs(after.minY - shown.read.minY) < 1, "\(shown.read.minY) -> \(after.minY)")
  }

  @Test("a message arriving at the newest end leaves the row read where it was")
  func newestRowLeavesTheRowReadAlone() async throws {
    let shown = try await showScrolledToTheMiddle(51...150)
    defer { Self.close(shown.window) }

    shown.list.append(151)
    try await settle()

    let after = try #require(shown.list.handle.frame(of: shown.read.key))
    #expect(abs(after.minY - shown.read.minY) < 1, "\(shown.read.minY) -> \(after.minY)")
  }

  @Test("a message arriving in a full window, which drops the oldest row, leaves the row read")
  func slidingWindowLeavesTheRowReadAlone() async throws {
    let shown = try await showScrolledToTheMiddle(51...150)
    defer { Self.close(shown.window) }

    shown.list.slide(to: 151)
    try await settle(1.2)

    let after = try #require(shown.list.handle.frame(of: shown.read.key))
    #expect(abs(after.minY - shown.read.minY) < 1, "\(shown.read.minY) -> \(after.minY)")
  }

  @Test("a full window at the newest message keeps the newest message at the bottom")
  func slidingWindowAtTheNewestFollowsIt() async throws {
    let list = BlockList(51...150)
    let (window, _) = try await show(list)
    defer { Self.close(window) }
    let before = try #require(list.handle.frame(of: "r150"))

    list.slide(to: 151)
    try await settle(1.2)

    let after = try #require(list.handle.frame(of: "r151"))
    #expect(abs(after.maxY - before.maxY) < 1, "\(before) -> \(after)")
  }

  @Test("a user scroll that lands while the older rows settle is not undone")
  func scrollWhileSettlingIsKept() async throws {
    // Given the older rows landed and the row read waiting to be put back
    let clock = TestClock()
    let shown = try await showScrolledToTheMiddle(51...150, settleClock: clock)
    defer { Self.close(shown.window) }

    shown.list.prepend(1...100)
    #expect(await waitUntil { clock.sleeperCount == 1 })
    shown.scrollView.contentOffset.y -= 200
    clock.advance(by: ChatRowViewport<BlockRow, Color>.settleDelay)
    try await settle(1.2)

    let after = try #require(shown.list.handle.frame(of: shown.read.key))
    #expect(abs(after.minY - (shown.read.minY + 200)) < 1.5, "\(shown.read.minY) -> \(after.minY)")
  }

  @Test("older rows grown for a jump leave the scroll to the jump")
  func jumpIsNotUndone() async throws {
    let shown = try await showScrolledToTheMiddle(51...150)
    defer { Self.close(shown.window) }

    shown.list.holdsPlace = false
    shown.list.prepend(1...100)
    #expect(await waitUntil { shown.list.handle.rowCount == 200 })
    shown.list.handle.scrollTo("r10", anchor: .center)
    try await settle(1.2)

    let target = try #require(shown.list.handle.frame(of: "r10"), "the target is not shown")
    #expect(target.maxY > 0 && target.minY < Self.size.height, "at \(target)")
  }

  @Test("a scroll asked for while older rows settle cuts the settle short")
  func scrollCutsTheSettleShort() async throws {
    // Given the older rows landed and the row read waiting to be put back, parked on a clock that
    // never moves
    let clock = TestClock()
    let shown = try await showScrolledToTheMiddle(51...150, settleClock: clock)
    defer { Self.close(shown.window) }
    shown.list.prepend(1...100)
    #expect(await waitUntil { clock.sleeperCount == 1 })

    // When a scroll is asked for
    shown.list.handle.scrollTo("r10", anchor: .center)

    // Then it cuts the wait short: the row is not put back, and the target stays where it went
    #expect(clock.sleeperCount == 0)
    try await settle(1.2)

    let target = try #require(shown.list.handle.frame(of: "r10"), "the target is not shown")
    #expect(target.maxY > 0 && target.minY < Self.size.height, "at \(target)")
  }

  @Test("a slow drag past tall rows toward the oldest and back never stalls the list")
  func slowDragPastTallRows() async throws {
    let list = BlockList(1...120, tallEvery: 12)
    let (window, scrollView) = try await show(list)
    defer { Self.close(window) }
    let bottom = scrollView.contentOffset.y
    for step in [-2, 2] as [CGFloat] {
      for _ in 0..<600 {
        scrollView.contentOffset.y += step
        try await Task.sleep(for: .milliseconds(16))
      }
    }
    try await settle()
    #expect(list.handle.visibleRange != nil)
    #expect(scrollView.contentOffset.y <= bottom + 1)
  }

  @Test("what is on screen is reported with the row count, newest row 0")
  func reportsTheRowsOnScreen() async throws {
    let list = BlockList(1...60)
    let (window, _) = try await show(list)
    defer { Self.close(window) }

    let sample = try #require(list.samples.last)
    let range = try #require(sample.range)
    // Opens on the newest rows, at the bottom
    #expect(sample.count == 60)
    #expect(range.first <= 1, "\(range)")
    #expect(range.last > range.first)
    #expect(!ChatListWindowing.isAwayFromLatest(range))
  }
}

/// `ChatRowTracker`: what it reports while a row is on its way back to its place.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct ChatRowTrackerTests {
  private final class Samples {
    var counts: [Int] = []
  }

  private func tracker(_ samples: Samples) -> ChatRowTracker {
    let tracker = ChatRowTracker()
    tracker.keys = ["b", "a"]
    tracker.viewportHeight = 100
    tracker.onSample = { _, count in samples.counts.append(count) }
    return tracker
  }

  @Test("what is on screen is looked at once the rows moved")
  func samplesWhenRowsMove() async throws {
    let samples = Samples()
    let tracker = tracker(samples)

    tracker.rowMoved("a", to: CGRect(x: 0, y: 0, width: 10, height: 10))
    try await Task.sleep(for: .milliseconds(250))

    #expect(samples.counts == [2])
  }

  @Test("nothing is reported while a row is on its way back, and the look comes after it")
  func holdsTheLookWhileRestoring() async throws {
    let samples = Samples()
    let tracker = tracker(samples)

    tracker.restore { try? await Task.sleep(for: .milliseconds(300)) }
    tracker.rowMoved("a", to: CGRect(x: 0, y: 0, width: 10, height: 10))
    try await Task.sleep(for: .milliseconds(200))
    #expect(samples.counts.isEmpty, "looked during the restore")

    try await Task.sleep(for: .milliseconds(400))
    #expect(samples.counts == [2])
  }

  @Test("a restore cut short lets the look go ahead")
  func cancelledRestoreEnds() async throws {
    let samples = Samples()
    let tracker = tracker(samples)

    tracker.restore { try? await Task.sleep(for: .seconds(30)) }
    tracker.rowMoved("a", to: CGRect(x: 0, y: 0, width: 10, height: 10))
    tracker.cancelRestore()
    try await Task.sleep(for: .milliseconds(300))

    #expect(samples.counts == [2])
  }
}
