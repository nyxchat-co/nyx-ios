import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxProtocol
import SwiftUI

/// Where one cell of an album stands, for the tile that fills it.
///
/// `position` is the cell's place in the whole message, from 1, for its spoken label: it counts on
/// across pages, so "Photo 6 of 9" is the sixth picture wherever it is. `total` is how many
/// pictures and videos the message has. `onFailure` reports a picture that did not decode (or
/// decoded after all) so the grid can say it in its one line; the cell itself only has room for a
/// badge.
struct AlbumCell {
  let position: Int
  let total: Int
  let onFailure: (String, AttachmentStatus?) -> Void
  /// What VoiceOver reads for the cell in place of "Photo 2 of 4", for a cell that is not one of
  /// an album (the media screen's).
  var label: String?
}

/// How the cells of one album page sit in the bubble's width (`docs/protocols/attachments.md`, "On
/// the device").
enum AlbumLayout: Equatable {
  /// One cell, the page's whole width.
  case single
  /// Two cells side by side.
  case pair
  /// One tall cell with two stacked beside it.
  case feature
  /// Two by two.
  case quad
}

/// A page of an album holds at most this many cells, the 2 by 2 of `AlbumLayout.quad`.
let albumPageSize = 4

func albumLayout(_ count: Int) -> AlbumLayout {
  switch count {
  case ...1: .single
  case 2: .pair
  case 3: .feature
  default: .quad
  }
}

/// How many cells each page of an album of `count` items has: full pages, then what is left.
func albumPageSizes(_ count: Int) -> [Int] {
  stride(from: 0, to: count, by: albumPageSize).map { min(albumPageSize, count - $0) }
}

/// What an album says and where it puts its cells, without the views.
enum AlbumModel {
  /// One page: the items it holds and the place of its first, from 1.
  struct Page: Identifiable, Equatable {
    /// The first item's id, so a page keeps its place when items before it come or go.
    let id: String
    let items: [AttachmentUi]
    let firstPosition: Int
  }

  /// The pictures and videos of a message that make one album, in item order, and the items that
  /// keep their own rows below it. Two or more pictures and videos make an album; one is a plain
  /// tile, left where it is among the rest.
  static func split(_ items: [AttachmentUi]) -> (album: [AttachmentUi]?, rest: [AttachmentUi]) {
    let visual = items.filter(\.isVisual)
    guard visual.count >= 2 else { return (nil, items) }
    return (visual, items.filter { !$0.isVisual })
  }

  /// The pages `items` make: of at most `albumPageSize` cells, numbered on across them.
  static func pages(_ items: [AttachmentUi]) -> [Page] {
    stride(from: 0, to: items.count, by: albumPageSize).map { start in
      let page = Array(items[start..<min(start + albumPageSize, items.count)])
      return Page(id: page[0].id, items: page, firstPosition: start + 1)
    }
  }

  /// The frames of the `count` cells of a page of `size`, in item order, `gap` apart.
  static func frames(count: Int, in size: CGSize, gap: CGFloat) -> [CGRect] {
    let halfWidth = (size.width - gap) / 2
    let halfHeight = (size.height - gap) / 2
    let rightX = halfWidth + gap
    let lowerY = halfHeight + gap
    switch albumLayout(count) {
    case .single:
      return [CGRect(origin: .zero, size: size)]
    case .pair:
      return [
        CGRect(x: 0, y: 0, width: halfWidth, height: size.height),
        CGRect(x: rightX, y: 0, width: halfWidth, height: size.height),
      ]
    case .feature:
      return [
        CGRect(x: 0, y: 0, width: halfWidth, height: size.height),
        CGRect(x: rightX, y: 0, width: halfWidth, height: halfHeight),
        CGRect(x: rightX, y: lowerY, width: halfWidth, height: halfHeight),
      ]
    case .quad:
      return [
        CGRect(x: 0, y: 0, width: halfWidth, height: halfHeight),
        CGRect(x: rightX, y: 0, width: halfWidth, height: halfHeight),
        CGRect(x: 0, y: lowerY, width: halfWidth, height: halfHeight),
        CGRect(x: rightX, y: lowerY, width: halfWidth, height: halfHeight),
      ]
    }
  }

  /// What VoiceOver reads for a cell: "Photo 2 of 4", or "Video 4 of 4" for a video.
  static func cellLabel(_ kind: AttachmentKind, _ cell: AlbumCell) -> String {
    if let label = cell.label { return label }
    return L10n.string(
      kind == .video ? .attachmentAlbumCellVideo : .attachmentAlbumCellPhoto,
      Int64(cell.position), Int64(cell.total))
  }

  /// The problem a cell carries as a badge: why its picture did not decode, or a state that will
  /// not come right. An organisation's verdict is the line's, and the cell stays as it is.
  static func badge(_ item: AttachmentUi, decodeFailure: AttachmentStatus?) -> AttachmentStatus? {
    decodeFailure ?? item.status.flatMap { $0.isTerminal ? $0 : nil }
  }

  /// The one line for the whole album: what cannot come right first, then an organisation's
  /// verdict, then where a pending item stands. `failures` are the pictures that did not decode,
  /// by item id.
  static func statusLine(
    _ items: [AttachmentUi], failures: [String: AttachmentStatus]
  ) -> AttachmentTileModel.StatusLine? {
    let shown =
      items.lazy.compactMap { item in
        badge(item, decodeFailure: failures[item.id]).map { ($0, item) }
      }
      .first
      ?? items.lazy.compactMap { item in
        item.status.flatMap { attachmentStatusIsFailure($0) ? ($0, item) : nil }
      }.first
      ?? items.lazy.compactMap { item in item.status.map { ($0, item) } }.first
    return shown.map { status, item in
      AttachmentTileModel.StatusLine(
        text: L10n.string(attachmentStatusText(status, kind: item.claimedKind)),
        isFailure: attachmentStatusIsFailure(status))
    }
  }
}

/// The dots under an album of several pages, and what a screen reader says and does with them: the
/// current page solid, the rest dim; "Page 1 of 3", announced when it changes, and "Next page" and
/// "Previous page" as actions, since the cells of the other pages are not on screen to be reached.
struct AlbumDotsModel: Equatable {
  let current: Int
  let count: Int

  /// "Page 1 of 3".
  var description: String {
    L10n.string(.attachmentAlbumPage, Int64(current + 1), Int64(count))
  }

  /// The two moves a screen reader is offered, in the order it lists them.
  enum Move: CaseIterable {
    case next, previous

    var label: String {
      L10n.string(self == .next ? .attachmentAlbumPageNext : .attachmentAlbumPagePrevious)
    }
  }

  /// The page `move` goes to, or nil at the end it cannot pass.
  func target(_ move: Move) -> Int? {
    switch move {
    case .next: current < count - 1 ? current + 1 : nil
    case .previous: current > 0 ? current - 1 : nil
    }
  }
}

/// The pictures and videos of one message as pages of at most four cells, one page in the bubble
/// at a time and a swipe to the next (`docs/protocols/attachments.md`, "On the device").
/// A page is the width of the album, its cells `NyxDimensions.attachmentAlbumGap` apart and only
/// its outer corners rounded. Every page is the same square of that width, so the list does not
/// jump between pages. With more than one page, dots under the grid say which.
///
/// With `edgeToEdge` the pictures run to the bubble's edge: the grid is the whole bubble's width and
/// the bubble cuts its corners. `meta` is the time line drawn in the bottom corner of the grid,
/// over whichever page is showing.
///
/// Each cell is the item's own tile, so thumbnails, progress, Download, Cancel and the export menu
/// behave as in a single-picture bubble. A cell has no line under it: a problem shows as a badge in
/// the cell, and the album says the first one once, underneath.
///
/// The pager only scrolls sideways, so a vertical drag over it is the chat list's. With more than
/// one page it keeps its horizontal drag from the row's swipe to reply: a touch on it is claimed
/// (`EnvironmentValues.rowDragClaim`) from its first move to its lift.
struct AlbumGrid<Tile: View>: View {
  let items: [AttachmentUi]
  let onBubble: NyxColor
  var edgeToEdge = false
  var meta: MediaMeta?
  @ViewBuilder let tile: (AttachmentUi, AlbumCell) -> Tile

  /// The pictures that did not decode, by item id, reported by their cells.
  @State private var failures: [String: AttachmentStatus] = [:]
  /// The id of the page in view, which the pager scrolls by.
  @State private var currentPage: String?
  /// Whether a finger is on the pager; reset by the system when it takes the gesture away.
  @GestureState private var isTouching = false
  @Environment(\.rowDragClaim) private var rowDragClaim

  var body: some View {
    let pages = AlbumModel.pages(items)
    let width = AttachmentBubbleDefaults.mediaWidth(edgeToEdge: edgeToEdge)
    let pageIndex = pages.firstIndex { $0.id == currentPage } ?? 0
    let report: (String, AttachmentStatus?) -> Void = { id, status in
      if failures[id] != status { failures[id] = status }
    }

    VStack(alignment: .leading, spacing: NyxDimensions.messageRowSpacing) {
      // Every page is a square of the album's width, so a last page of one is that picture's own
      // bubble and the album is the size of any other picture
      ScrollView(.horizontal) {
        LazyHStack(spacing: NyxDimensions.messageRowSpacing) {
          ForEach(pages) { page in
            AlbumPageView(
              page: page, total: items.count, width: width, onFailure: report, tile: tile
            )
            .frame(width: width, height: width)
            // The bubble cuts an edge-to-edge grid; a padded one is rounded here
            .clipShapeUnless(edgeToEdge, AttachmentBubbleDefaults.tileShape)
          }
        }
        .scrollTargetLayout()
      }
      .scrollIndicators(.hidden)
      .scrollTargetBehavior(.viewAligned(limitBehavior: .always))
      .scrollPosition(id: $currentPage)
      .simultaneousGesture(pagerClaim(isPaged: pages.count > 1))
      .onChange(of: isTouching) { _, touching in
        if !touching { rowDragClaim.release() }
      }
      .onDisappear { rowDragClaim.release() }
      .frame(width: width, height: width)
      .overlay {
        if let meta { MediaTimeOverlay(meta: meta) }
      }

      if pages.count > 1 {
        AlbumDots(
          model: AlbumDotsModel(current: pageIndex, count: pages.count), width: width,
          onBubble: onBubble,
          onMove: { move in
            let model = AlbumDotsModel(current: pageIndex, count: pages.count)
            guard let target = model.target(move) else { return }
            withAnimation { currentPage = pages[target].id }
          })
      }

      StatusLineView(line: AlbumModel.statusLine(items, failures: failures), onBubble: onBubble)
        .padding(edgeToEdge ? NyxDimensions.messageBubblePadding : 0)
    }
  }

  /// The touch on the pager, held for its own swipe while the album has pages to swipe to.
  private func pagerClaim(isPaged: Bool) -> some Gesture {
    DragGesture(minimumDistance: 0)
      .updating($isTouching) { _, touching, _ in touching = isPaged }
      .onChanged { _ in if isPaged { rowDragClaim.claim() } }
      .onEnded { _ in rowDragClaim.release() }
  }
}

/// One page: its cells in the layout their count gets, numbered on from the page's first place.
private struct AlbumPageView<Tile: View>: View {
  let page: AlbumModel.Page
  let total: Int
  let width: CGFloat
  let onFailure: (String, AttachmentStatus?) -> Void
  @ViewBuilder let tile: (AttachmentUi, AlbumCell) -> Tile

  var body: some View {
    let size = CGSize(width: width, height: width)
    let frames = AlbumModel.frames(
      count: page.items.count, in: size, gap: NyxDimensions.attachmentAlbumGap)
    ZStack(alignment: .topLeading) {
      ForEach(Array(page.items.enumerated()), id: \.element.id) { index, item in
        tile(
          item,
          AlbumCell(position: page.firstPosition + index, total: total, onFailure: onFailure)
        )
        .frame(width: frames[index].width, height: frames[index].height)
        .offset(x: frames[index].minX, y: frames[index].minY)
      }
    }
    .frame(width: size.width, height: size.height, alignment: .topLeading)
  }
}

/// The dots: one focusable element for a screen reader, "Page 1 of 3", announced when it changes,
/// with the page actions.
private struct AlbumDots: View {
  let model: AlbumDotsModel
  let width: CGFloat
  let onBubble: NyxColor
  let onMove: (AlbumDotsModel.Move) -> Void

  var body: some View {
    HStack(spacing: NyxDimensions.spacingSmall) {
      ForEach(0..<model.count, id: \.self) { page in
        Circle()
          .fill(
            onBubble.copy(alpha: page == model.current ? 1 : AttachmentBubbleDefaults.trackAlpha)
              .color
          )
          .frame(
            width: NyxDimensions.attachmentAlbumDotSize,
            height: NyxDimensions.attachmentAlbumDotSize)
      }
    }
    .frame(width: width)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(model.description)
    .accessibilityAction(named: AlbumDotsModel.Move.next.label) { onMove(.next) }
    .accessibilityAction(named: AlbumDotsModel.Move.previous.label) { onMove(.previous) }
    .onChange(of: model.current) { PoliteAnnouncement.post(model.description) }
  }
}
