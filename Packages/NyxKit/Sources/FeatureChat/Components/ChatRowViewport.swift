import SwiftUI

/// What a `ChatRowViewport` hands to the screen that holds it: a way to scroll to a row, and the
/// rows on screen.
///
/// A class the screen keeps in `@State` and never observes: a scroll position that changed does
/// not draw the screen again, it only runs the closures given to the viewport.
@MainActor
final class ChatScrollHandle {
  fileprivate var scroll: ((String, UnitPoint) -> Void)?
  fileprivate weak var tracker: ChatRowTracker?

  /// Scrolls to the row `key`, placing it at `anchor` of the viewport. A call inside
  /// `withAnimation` animates. A row still on its way back to its place is let be: the scroll
  /// asked for here is the one that counts.
  func scrollTo(_ key: String, anchor: UnitPoint) {
    tracker?.cancelRestore()
    scroll?(key, anchor)
  }

  /// The indexes, newest row 0, of the first and the last row on screen right now; nil when no row
  /// is.
  var visibleRange: ChatListWindowing.VisibleRange? { tracker?.range }

  /// The frame the row `key` last reported, in the viewport's coordinates; nil for a row that is
  /// not realized.
  func frame(of key: String) -> CGRect? { tracker?.frame(of: key) }

  /// How many rows the viewport holds, the ones it was last given.
  var rowCount: Int { tracker?.keys.count ?? 0 }
}

/// Which rows of a `ChatRowViewport` are on screen, from the frame each realized row reports.
///
/// Appearing and disappearing are no measure of it: a lazy stack realizes a row or two beyond the
/// edge before it shows, and the row held still while older ones are added must be one the user
/// sees.
@MainActor
final class ChatRowTracker {
  private var frames: [String: CGRect] = [:]
  private var sampling: Task<Void, Never>?
  private var restoring: Task<Void, Never>?

  /// The row keys, newest first.
  var keys: [String] = []

  /// The height of the viewport the frames are measured in.
  var viewportHeight: CGFloat = 0

  /// Where the top of the rows' content is, in the viewport's coordinates: the scroll offset,
  /// negated. Rows added or dropped above the ones on screen leave it alone.
  var contentTop: CGFloat = 0

  /// Told what is on screen, at most once per `ChatListWindowing.sampleInterval` while it
  /// changes.
  var onSample: ((ChatListWindowing.VisibleRange?, Int) -> Void)?

  /// The keys of the rows that reach into the viewport.
  var visibleKeys: Set<String> {
    Set(frames.filter { $0.value.maxY > 0 && $0.value.minY < viewportHeight }.keys)
  }

  var range: ChatListWindowing.VisibleRange? {
    ChatListWindowing.visibleRange(of: visibleKeys, in: keys)
  }

  /// The frame the row `key` last reported, in the viewport's coordinates; nil for a row that is
  /// not realized.
  func frame(of key: String) -> CGRect? { frames[key] }

  func rowMoved(_ key: String, to frame: CGRect) {
    frames[key] = frame
    scheduleSample()
  }

  func rowGone(_ key: String) {
    frames[key] = nil
    scheduleSample()
  }

  /// Runs `body` as the restore of a row's place. What is on screen is not looked at until it is
  /// done, or cut short: rows that have just landed above a row on its way back would count as
  /// being near the oldest one, and ask for a page the user has not reached.
  func restore(_ body: @escaping @MainActor () async -> Void) {
    restoring?.cancel()
    restoring = Task { @MainActor [weak self] in
      await body()
      guard !Task.isCancelled else { return }
      self?.endRestore()
    }
  }

  /// Cuts a restore short, for a scroll that sets the position itself.
  func cancelRestore() {
    guard restoring != nil else { return }
    restoring?.cancel()
    endRestore()
  }

  private func endRestore() {
    restoring = nil
    scheduleSample()
  }

  private func scheduleSample() {
    guard sampling == nil else { return }
    sampling = Task { [weak self] in
      try? await Task.sleep(for: ChatListWindowing.sampleInterval)
      guard let self, !Task.isCancelled else { return }
      sampling = nil
      // The restore ends with a look of its own
      guard restoring == nil else { return }
      onSample?(range, keys.count)
    }
  }

  deinit {
    sampling?.cancel()
    restoring?.cancel()
  }
}

/// The rows of a conversation in a scroll view, newest at the bottom, for a list that holds the
/// newest messages only.
///
/// `rows` come newest first, as `buildChatRows` lists them, and are drawn in reverse with the view
/// anchored at the bottom. Android's reversed `LazyColumn` keeps the row the user reads when rows
/// are added at its end; a bottom-anchored scroll view keeps its offset from the top instead, so
/// the content moves down by what was added. A page of older rows lands above the rows on screen,
/// and a message arriving in a full window drops the oldest row. When `holdsPlace` and the oldest
/// row held changes, the oldest row on screen that is still there goes back to where it was, moved
/// by what the user has scrolled since, unless the scroll view has kept it, or the user stands at
/// the newest message, which the scroll view follows on its own. `holdsPlace` is off for a window
/// grown to reach a row that is then scrolled to, which owns the position.
///
/// `onSample` is told which rows are on screen, and how many rows there are, as the list scrolls,
/// at most ten times a second. The rows are `Row`s of any type with a string id, which the screen
/// draws through `content`.
struct ChatRowViewport<Row: Identifiable, Content: View>: View where Row.ID == String {
  /// How long after the rows changed the row held still is looked at again, once the rows have
  /// been laid out.
  static var settleDelay: Duration { .milliseconds(60) }

  let rows: [Row]
  let spacing: CGFloat
  let verticalPadding: CGFloat
  let holdsPlace: Bool
  /// Whether the user reads the newest message, so a change of the list's size keeps the bottom in
  /// place. Away from it the top stays put instead: a second anchor there fights the lazy stack's
  /// own, and on iOS 26 the two can trade a tall row across the top edge without end.
  var followsNewest = true
  let handle: ChatScrollHandle
  /// What the settle delay runs on. A test that has to act while a row waits to be put back parks
  /// it on a clock of its own, so it does not race the 60 ms.
  var settleClock: any Clock<Duration> = ContinuousClock()
  let onSample: (ChatListWindowing.VisibleRange?, Int) -> Void
  /// Told when a finger drags the list and when its offset changes, which the floating date reads
  /// the user's own scrolling from.
  var scrollActivity: FloatingDateController?
  @ViewBuilder let content: (Row) -> Content

  @State private var tracker = ChatRowTracker()
  private static var space: String { "chat-row-viewport" }

  var body: some View {
    let keys = rows.map(\.id)

    ScrollViewReader { proxy in
      ScrollView {
        // Only the gap inside a run; rows that open a run add the rest themselves
        LazyVStack(spacing: spacing) {
          ForEach(rows.reversed()) { row in
            content(row)
              .id(row.id)
              .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .named(Self.space))
              } action: {
                tracker.rowMoved(row.id, to: $0)
              }
              .onDisappear { tracker.rowGone(row.id) }
          }
        }
        .padding(.vertical, verticalPadding)
        .onGeometryChange(for: CGFloat.self) {
          $0.frame(in: .named(Self.space)).minY
        } action: {
          tracker.contentTop = $0
          scrollActivity?.offsetChanged()
        }
      }
      .coordinateSpace(.named(Self.space))
      .modifier(UserScrollDetection { scrollActivity?.drag($0) })
      .defaultScrollAnchor(.bottom)
      .modifier(SizeChangeAnchor(followsNewest: followsNewest))
      .scrollDismissesKeyboard(.interactively)
      .onGeometryChange(for: CGFloat.self) {
        $0.size.height
      } action: {
        tracker.viewportHeight = $0
      }
      .onAppear {
        tracker.keys = keys
        tracker.onSample = onSample
        handle.tracker = tracker
        handle.scroll = { key, anchor in proxy.scrollTo(key, anchor: anchor) }
      }
      .onChange(of: keys) { old, new in
        // What was on screen before the rows below it moved
        let anchor =
          holdsPlace && !isAtNewest(old)
          ? ChatListWindowing.anchorAfterWindowChange(
            old: old, new: new, visible: tracker.visibleKeys)
          : nil
        let before = anchor.flatMap { tracker.frame(of: $0) }
        let contentTop = tracker.contentTop
        tracker.keys = new
        guard let anchor, let before else { return }
        tracker.restore { @MainActor in
          // The oldest row held changed, and the scroll view kept its offset, not the row: the
          // row goes back to where it was, moved by what the user has scrolled meanwhile
          try? await settleClock.sleep(for: Self.settleDelay)
          guard !Task.isCancelled else { return }
          // Kept where it was, by the scroll view or by there being nothing to keep it from
          let now = tracker.frame(of: anchor)
          if let now, abs(now.minY - before.minY) <= 1 { return }
          let top = before.minY + tracker.contentTop - contentTop
          if let now, abs(now.minY - top) <= 1 { return }
          // A place off screen is one the lazy stack never draws the row at
          guard top > -before.height, top < tracker.viewportHeight else { return }
          proxy.scrollTo(
            anchor,
            anchor: ChatListWindowing.anchorPoint(
              placingTopAt: top, rowHeight: before.height,
              viewportHeight: tracker.viewportHeight))
        }
      }
    }
  }

  /// Whether the newest of `keys` is in the viewport with nothing below it: the user reads the end
  /// of the conversation, which a bottom-anchored scroll view follows when rows change.
  private func isAtNewest(_ keys: [String]) -> Bool {
    guard let newest = keys.first, let frame = tracker.frame(of: newest) else { return false }
    return frame.maxY + verticalPadding <= tracker.viewportHeight + 1
  }
}

/// Tells whether a finger is dragging the list. Only a finger on the list makes a scroll the
/// user's. Where the scroll view reports its phase that is `.interacting`; before iOS 18 it is a
/// drag of a few points on the list, which the system resets when it takes the touch away.
private struct SizeChangeAnchor: ViewModifier {
  let followsNewest: Bool

  func body(content: Content) -> some View {
    if #available(iOS 18, *) {
      content.defaultScrollAnchor(followsNewest ? .bottom : .top, for: .sizeChanges)
    } else {
      content
    }
  }
}

private struct UserScrollDetection: ViewModifier {
  let onDragging: (Bool) -> Void
  @GestureState private var isDragging = false
  /// How far a finger moves before the list counts as dragged, in points.
  private static let dragSlop: CGFloat = 8

  func body(content: Content) -> some View {
    if #available(iOS 18, *) {
      content.onScrollPhaseChange { _, phase in
        onDragging(phase == .interacting)
      }
    } else {
      content
        .simultaneousGesture(
          DragGesture(minimumDistance: Self.dragSlop)
            .updating($isDragging) { _, state, _ in state = true }
        )
        .onChange(of: isDragging) { _, dragging in onDragging(dragging) }
    }
  }
}
