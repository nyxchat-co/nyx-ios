import SwiftUI

/// The two ends of a tab's header: the title's size and tracking, large at the top of the list and
/// small once it has been scrolled. Every header is padded alike.
public struct TabHeaderMetrics: Hashable, Sendable {
  public var largeSize: CGFloat
  public var smallSize: CGFloat
  public var largeTracking: CGFloat
  public var smallTracking: CGFloat

  public init(
    largeSize: CGFloat = .ui(36), smallSize: CGFloat = .ui(24),
    largeTracking: CGFloat = .ui(-1.8), smallTracking: CGFloat = .ui(-1.2)
  ) {
    self.largeSize = largeSize
    self.smallSize = smallSize
    self.largeTracking = largeTracking
    self.smallTracking = smallTracking
  }

  /// The title: Bricolage Grotesque in the line of `bodyLarge`.
  public func titleStyle(progress: CGFloat) -> NyxTextStyle {
    NyxTypography.ambient.merging(
      fontFamily: .bricolageGrotesque, fontWeight: .normal,
      fontSize: TabHeaderSize.value(from: largeSize, to: smallSize, progress: progress),
      letterSpacing: TabHeaderSize.value(
        from: largeTracking, to: smallTracking, progress: progress))
  }

  /// The air above and below the title's row.
  public func padding(progress: CGFloat) -> CGFloat {
    TabHeaderSize.value(
      from: NyxDimensions.tabHeaderVerticalPadding,
      to: NyxDimensions.tabHeaderVerticalPaddingCompact, progress: progress)
  }
}

/// How far a tab's header is from large to small.
public enum TabHeaderSize {
  /// 0 is large and 1 is small. The header is small once `difference`, what it loses in height, has
  /// been scrolled past `offset` 0, the top of the list. A list counts no further than it can
  /// scroll (`scrollable`), so one that does not scroll stays large when it bounces.
  public static func progress(
    offset: CGFloat, scrollable: CGFloat, difference: CGFloat
  ) -> CGFloat {
    guard difference > 0 else { return 0 }
    // Whole points: a list sized to its screen can come out a fraction of a point longer
    return min(max(min(offset, scrollable.rounded(.down)) / difference, 0), 1)
  }

  /// The value at `progress` between the two ends, each end given exactly.
  public static func value(from large: CGFloat, to small: CGFloat, progress: CGFloat) -> CGFloat {
    if progress <= 0 { return large }
    if progress >= 1 { return small }
    return large + (small - large) * progress
  }
}

/// Where a list stands: how far it is past its top, and how far it can go.
struct TabListPosition: Equatable, Sendable {
  var offset: CGFloat = 0
  var scrollable: CGFloat = 0
}

/// What a tab's list tells its header. Only the header reads `progress`, which changes over the few
/// points the header shrinks in and no further, so scrolling evaluates nothing else.
@MainActor
@Observable
final class TabHeaderScroll {
  private(set) var progress: CGFloat = 0
  @ObservationIgnored private var position = TabListPosition()
  /// What lies above the top of the list and is scrolled out of sight at rest, a filter row.
  @ObservationIgnored private var lead: CGFloat = 0
  @ObservationIgnored private var difference: CGFloat = 0

  func move(to position: TabListPosition) {
    self.position = position
    update()
  }

  func setLead(_ lead: CGFloat) {
    self.lead = lead
    update()
  }

  func setDifference(_ difference: CGFloat) {
    self.difference = difference
    update()
  }

  private func update() {
    let next = TabHeaderSize.progress(
      offset: position.offset - lead, scrollable: position.scrollable - lead,
      difference: difference)
    if next != progress { progress = next }
  }
}

/// What the header gives the views under it.
struct TabHeaderSpace: Sendable {
  var scroll: TabHeaderScroll?
  /// The room above the first row: the large header's.
  var top: CGFloat = 0
  /// What the header loses in height as it shrinks.
  var collapse: CGFloat = 0
}

private struct TabHeaderSpaceKey: EnvironmentKey {
  static let defaultValue = TabHeaderSpace()
}

extension EnvironmentValues {
  var tabHeaderSpace: TabHeaderSpace {
    get { self[TabHeaderSpaceKey.self] }
    set { self[TabHeaderSpaceKey.self] = newValue }
  }
}

/// The room above and below a tab's content that its header takes.
public struct TabHeaderTopSpace: DynamicProperty {
  @Environment(\.tabHeaderSpace) private var space

  public init() {}

  /// The room above the first row.
  public var top: CGFloat { space.top }
  /// What the header loses in height as it shrinks, which a row pinned under it follows.
  public var collapse: CGFloat { space.collapse }
}

/// A tab: its header over its content.
///
/// The header lies over the content and the content keeps a top inset of the large header's
/// height, so shrinking moves neither the viewport nor the offset. A list takes the inset with
/// `underTabHeader()` and reports where it stands with `reportsTabScroll()`; what does not scroll
/// stands `belowTabHeader()`.
///
/// The strips under the header take their height from the content instead, so one that comes or
/// goes moves the rows with it and leaves the list where it stands.
///
/// While rows are picked, `selection` takes the place of the title and the button at the height the
/// header stands at, so no row moves under the finger. With `showsHeader` off, as in search, `bar`
/// stands above the content instead.
public struct TabHeaderScaffold<
  Trailing: View, Selection: View, Bar: View, Accessory: View, Content: View
>: View {
  let title: String
  let titleColor: NyxColor
  let background: NyxColor
  let metrics: TabHeaderMetrics
  let showsHeader: Bool
  let isSelecting: Bool
  let trailing: Trailing
  let selection: Selection
  let bar: Bar
  /// The strips that stay under the header.
  let accessory: Accessory
  let content: Content

  @State private var scroll = TabHeaderScroll()
  @State private var largeHeight: CGFloat = 0
  @State private var smallHeight: CGFloat = 0
  @State private var accessoryHeight: CGFloat = 0
  @State private var selectionHeight: CGFloat = 0

  public init(
    title: String, titleColor: NyxColor, background: NyxColor,
    metrics: TabHeaderMetrics = TabHeaderMetrics(),
    showsHeader: Bool = true, isSelecting: Bool = false,
    @ViewBuilder trailing: () -> Trailing,
    @ViewBuilder selection: () -> Selection = { EmptyView() },
    @ViewBuilder bar: () -> Bar = { EmptyView() },
    @ViewBuilder accessory: () -> Accessory = { EmptyView() },
    @ViewBuilder content: () -> Content
  ) {
    self.title = title
    self.titleColor = titleColor
    self.background = background
    self.metrics = metrics
    self.showsHeader = showsHeader
    self.isSelecting = isSelecting
    self.trailing = trailing()
    self.selection = selection()
    self.bar = bar()
    self.accessory = accessory()
    self.content = content()
  }

  public var body: some View {
    // A selection bar taller than the small header stops the shrinking at its own height
    let shortest = max(smallHeight, isSelecting ? selectionHeight : 0)
    let space =
      showsHeader
      ? TabHeaderSpace(
        scroll: scroll, top: largeHeight, collapse: max(0, largeHeight - shortest))
      : TabHeaderSpace()
    VStack(spacing: 0) {
      if !showsHeader {
        bar
        accessory
      }
      content
        .environment(\.tabHeaderSpace, space)
        .padding(.top, showsHeader ? accessoryHeight : 0)
    }
    .overlay(alignment: .top) {
      if showsHeader {
        VStack(spacing: 0) {
          ScrollingTabHeader(
            scroll: scroll, largeHeight: largeHeight, smallHeight: smallHeight
          ) { progress in
            if isSelecting {
              selection
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { selectionHeight = $0 }
            } else {
              row(progress: progress, trailing: trailing)
            }
          }
          VStack(spacing: 0) { accessory }
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { accessoryHeight = $0 }
        }
        .background(background.color.ignoresSafeArea(edges: .top))
      }
    }
    .background(alignment: .top) {
      measure(progress: 0) { largeHeight = $0 }
      measure(progress: 1) { smallHeight = $0 }
    }
    .onChange(of: largeHeight - smallHeight, initial: true) { _, difference in
      scroll.setDifference(difference)
    }
  }

  private func row(progress: CGFloat, trailing: some View) -> some View {
    let padding = metrics.padding(progress: progress)
    return HStack(spacing: 0) {
      Text(title)
        .nyxTextStyleInLineBox(metrics.titleStyle(progress: progress))
        .foregroundStyle(titleColor)
        // One line at any text size: a title too wide for its place is drawn smaller
        .lineLimit(1)
        .minimumScaleFactor(0.4)
        .accessibilityAddTraits(.isHeader)
      Spacer(minLength: 0)
      trailing
    }
    .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
    .padding(.vertical, padding)
    .frame(maxWidth: .infinity)
  }

  /// The header at one of its ends, out of sight, for its height at this text size.
  private func measure(progress: CGFloat, height: @escaping (CGFloat) -> Void) -> some View {
    row(progress: progress, trailing: NyxIconButtonSpace())
      .fixedSize(horizontal: false, vertical: true)
      .onGeometryChange(for: CGFloat.self, of: \.size.height, action: height)
      .hidden()
      .accessibilityHidden(true)
  }
}

/// The header that follows the list: the one view that is evaluated again as the list scrolls.
private struct ScrollingTabHeader<Row: View>: View {
  let scroll: TabHeaderScroll
  let largeHeight: CGFloat
  let smallHeight: CGFloat
  @ViewBuilder let row: (CGFloat) -> Row

  var body: some View {
    let progress = scroll.progress
    row(progress)
      // At least as tall as the list has left room for, and never shorter than what it shows
      .frame(
        minHeight: TabHeaderSize.value(from: largeHeight, to: smallHeight, progress: progress)
      )
      .fixedSize(horizontal: false, vertical: true)
  }
}

extension View {
  /// On the `ScrollView` of a tab: the room for the header above its first row.
  public func underTabHeader() -> some View {
    modifier(UnderTabHeader())
  }

  /// On the content of that `ScrollView`: tells the header where the list stands. `lead` is what
  /// lies above the top of the list and is scrolled out of sight at rest.
  public func reportsTabScroll(lead: CGFloat = 0) -> some View {
    modifier(ReportsTabScroll(lead: lead))
  }

  /// On what stands under the header without scrolling, which leaves the header large.
  public func belowTabHeader() -> some View {
    modifier(BelowTabHeader())
  }
}

private struct UnderTabHeader: ViewModifier {
  @Environment(\.tabHeaderSpace) private var space

  func body(content: Content) -> some View {
    content
      .contentMargins(.top, space.top, for: .scrollContent)
      .contentMargins(.top, space.top - space.collapse, for: .scrollIndicators)
  }
}

private struct ReportsTabScroll: ViewModifier {
  let lead: CGFloat
  @Environment(\.tabHeaderSpace) private var space

  func body(content: Content) -> some View {
    content
      .onGeometryChange(for: TabListPosition.self) { proxy in
        let viewport = proxy.bounds(of: .scrollView)?.height ?? proxy.size.height
        return TabListPosition(
          offset: -proxy.frame(in: .scrollView).minY, scrollable: proxy.size.height - viewport)
      } action: { position in
        space.scroll?.move(to: position)
      }
      .onChange(of: lead, initial: true) { _, lead in space.scroll?.setLead(lead) }
  }
}

private struct BelowTabHeader: ViewModifier {
  @Environment(\.tabHeaderSpace) private var space

  func body(content: Content) -> some View {
    content
      .padding(.top, space.top)
      .onAppear {
        space.scroll?.setLead(0)
        space.scroll?.move(to: TabListPosition())
      }
  }
}
