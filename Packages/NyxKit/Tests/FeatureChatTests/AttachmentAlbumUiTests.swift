import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxProtocol
import NyxTestSupport
import SwiftUI
import Testing

@testable import FeatureChat

/// The album of a message with two or more pictures and videos (`docs/protocols/attachments.md`,
/// "On the device"): the layout each count gets, the cells' spoken labels, and the per-item
/// controls that stay in the cells. nyx-android's `AttachmentAlbumUiTest`, under its names.
///
/// Android reads the composition's semantics tree. The geometry of the cells is read from frames
/// the real `AlbumGrid` lays out around cells that report them (`AlbumGridLayoutTests`); what a
/// cell says, offers and carries is read from the models the tiles draw (`AlbumModel`,
/// `AttachmentTileModel`, `AlbumDotsModel`). A tap, a long press and a swipe are the views' own
/// gestures: what they do is the closure the cell is built with, which carries the cell's own item
/// by construction, and what the item offers is `AttachmentTileModel`'s. The pager's later pages
/// are laid out lazily as they scroll in, so their cells are read from `AlbumModel.pages` and
/// `AlbumModel.frames`, which the page view places them by.
@MainActor
@Suite
struct AttachmentAlbumUiTests {
  // MARK: Layout

  @Test("should split the items into pages of four, the last with what is left")
  func pageSizes() {
    #expect(albumPageSizes(1) == [1])
    #expect(albumPageSizes(4) == [4])
    #expect(albumPageSizes(5) == [4, 1])
    #expect(albumPageSizes(6) == [4, 2])
    #expect(albumPageSizes(9) == [4, 4, 1])
    #expect(albumPageSizes(0).isEmpty)
  }

  @Test("should give each page the layout of its count")
  func layouts() {
    #expect(albumLayout(1) == .single)
    #expect(albumLayout(2) == .pair)
    #expect(albumLayout(3) == .feature)
    #expect(albumLayout(4) == .quad)
  }

  @Test("a single picture stays the plain tile, with no album label")
  func singleStaysPlain() {
    let split = AlbumModel.split(Self.photos(1))

    #expect(split.album == nil)
    #expect(split.rest.map(\.id) == ["photo-1"])
  }

  @Test("two pictures sit side by side, equal")
  func twoSideBySide() {
    let frames = AlbumModel.frames(count: 2, in: Self.page, gap: Self.gap)

    #expect(frames[0].size == frames[1].size)
    #expect(frames[0].minY == frames[1].minY)
    #expect(frames[1].minX >= frames[0].maxX)
    #expect(abs(frames[1].minX - frames[0].maxX - Self.gap) < 1e-9)
  }

  @Test("three pictures are one tall cell and two stacked beside it")
  func threeFeature() {
    let frames = AlbumModel.frames(count: 3, in: Self.page, gap: Self.gap)
    let (large, top, bottom) = (frames[0], frames[1], frames[2])

    #expect(top.size == bottom.size)
    #expect(large.height == top.height + bottom.height + (bottom.minY - top.maxY))
    #expect(large.width == top.width)
    #expect(top.minX >= large.maxX)
    #expect(bottom.minY >= top.maxY)
  }

  @Test("four pictures are two by two")
  func fourQuad() {
    let frames = AlbumModel.frames(count: 4, in: Self.page, gap: Self.gap)

    #expect(Set(frames.map { "\($0.width)x\($0.height)" }).count == 1)
    #expect(frames[0].minY == frames[1].minY)
    #expect(frames[2].minY == frames[3].minY)
    #expect(frames[2].minY > frames[0].maxY - 0.5)
    #expect(AlbumModel.pages(Self.photos(4)).count == 1)
  }

  @Test("six pictures are a 2 by 2 and a page of two, numbered on across pages")
  func sixPictures() {
    let pages = AlbumModel.pages(Self.photos(6))

    #expect(pages.map(\.items.count) == [4, 2])
    #expect(pages.map(\.firstPosition) == [1, 5])
    #expect(pages[1].items.map(\.id) == ["photo-5", "photo-6"])
    let frames = AlbumModel.frames(count: 2, in: Self.page, gap: Self.gap)
    #expect(frames[0].size == frames[1].size)
    #expect(frames[0].minY == frames[1].minY)
    // The shorter page sits at the top of the same square
    #expect(frames[0].minY == 0)
    #expect(frames[0].height == Self.page.height)
  }

  @Test("a last page of one is the full width and sits at the top of the same height")
  func lastPageOfOne() {
    let pages = AlbumModel.pages(Self.photos(9))
    let first = AlbumModel.frames(count: 4, in: Self.page, gap: Self.gap)[0]

    #expect(pages.map(\.items.count) == [4, 4, 1])
    let ninth = AlbumModel.frames(count: 1, in: Self.page, gap: Self.gap)[0]
    #expect(ninth.width >= first.width * 2)
    #expect(ninth.minY == 0)
    #expect(ninth.height == Self.page.height)
  }

  @Test("the indicator shows only with more than one page, and says which")
  func indicator() {
    #expect(AlbumModel.pages(Self.photos(4)).count == 1)
    #expect(AlbumModel.pages(Self.photos(5)).count == 2)

    #expect(AlbumDotsModel(current: 0, count: 2).description == "Page 1 of 2")
    #expect(AlbumDotsModel(current: 1, count: 2).description == "Page 2 of 2")
  }

  @Test("a screen reader can go to the next and the previous page")
  func screenReaderMoves() {
    #expect(AlbumDotsModel.Move.allCases.map(\.label) == ["Next page", "Previous page"])

    let first = AlbumDotsModel(current: 0, count: 3)
    #expect(first.target(.next) == 1)
    #expect(first.target(.previous) == nil)
    let last = AlbumDotsModel(current: 2, count: 3)
    #expect(last.target(.next) == nil)
    #expect(last.target(.previous) == 1)
  }

  @Test("a cell on the second page opens the viewer on its own item")
  func secondPageCellOpensItsItem() {
    let sixth = AlbumModel.pages(Self.photos(6))[1].items[1]

    #expect(sixth.id == "photo-6")
    // The tile is built for this item, so the tap it offers is this item's own
    #expect(AttachmentTileModel.of(sixth).gestures.tap == .open)
    let label = AlbumModel.cellLabel(
      .image, AlbumCell(position: 6, total: 6, onFailure: { _, _ in }))
    #expect(label == "Photo 6 of 6")
  }

  // MARK: Behaviour of the cells

  @Test("a cell opens the viewer on its own item, and a video cell says it is a video")
  func cellAndVideoLabels() {
    let items = Self.photos(3) + [Self.video("clip", number: 4)]
    let pages = AlbumModel.pages(items)
    let none: (String, AttachmentStatus?) -> Void = { _, _ in }

    #expect(pages.count == 1)
    #expect(AttachmentTileModel.of(items[1]).gestures.tap == .open)
    #expect(AttachmentTileModel.of(items[3]).gestures.tap == .open)
    #expect(
      AlbumModel.cellLabel(.image, AlbumCell(position: 2, total: 4, onFailure: none))
        == "Photo 2 of 4")
    #expect(
      AlbumModel.cellLabel(.video, AlbumCell(position: 4, total: 4, onFailure: none))
        == "Video 4 of 4")
  }

  @Test("three photos and a file are one grid with the file card under it")
  func photosAndFile() {
    let split = AlbumModel.split(Self.photos(3) + [Self.file])

    #expect(split.album?.map(\.id) == ["photo-1", "photo-2", "photo-3"])
    #expect(split.rest.map(\.id) == ["file-1"])
  }

  @Test("a file ahead of the photos still sits below the grid")
  func fileAheadOfPhotos() {
    let split = AlbumModel.split([Self.file] + Self.photos(2))

    #expect(split.album?.map(\.id) == ["photo-1", "photo-2"])
    #expect(split.rest.map(\.id) == ["file-1"])
  }

  @Test("a download in a cell keeps its ring with Cancel, naming the cell's own item")
  func downloadKeepsItsRing() {
    var downloading = Self.photo(2)
    downloading.state = .downloading
    downloading.progress = 0.4
    downloading.actions = [.cancelDownload]
    downloading.status = .downloading

    let control = AttachmentTileModel.of(downloading).control

    // The ring's Cancel is the cell's item's: the tile is built for this item
    #expect(control == .ring(progress: 0.4, cancel: .cancelDownload))
    #expect(AlbumModel.badge(downloading, decodeFailure: nil) == nil)
  }

  @Test("a remote cell offers Download and a long press exports a received one that is here")
  func remoteAndExport() {
    var remote = Self.photo(2)
    remote.state = .remote
    remote.actions = [.download]

    guard case .button(_, let label, let action) = AttachmentTileModel.of(remote).control else {
      Issue.record("a remote cell offers a button")
      return
    }
    #expect(label == "Download")
    #expect(action == .download)
    #expect(AttachmentTileModel.of(Self.photo(1)).gestures.longPress == .export)
  }

  @Test("a damaged cell carries a badge and the album says it once under the grid")
  func damagedBadgeAndOneLine() {
    func corrupt(_ number: Int) -> AttachmentUi {
      var item = Self.photo(number)
      item.status = .corrupt
      item.actions = []
      return item
    }
    let items = [Self.photo(1), corrupt(2), corrupt(3)]

    let badges = items.compactMap { AlbumModel.badge($0, decodeFailure: nil) }
    #expect(badges == [.corrupt, .corrupt], "a badge in each damaged cell")
    #expect(
      L10n.string(attachmentStatusText(.corrupt, kind: .image)) == "Couldn't be opened (damaged)")
    #expect(
      AlbumModel.statusLine(items, failures: [:])?.text == "Couldn't be opened (damaged)",
      "one line for the album")
  }

  @Test("a picture that did not decode is a badge, and the line says it")
  func decodeFailureBadge() {
    let items = Self.photos(2)

    #expect(AlbumModel.badge(items[0], decodeFailure: .unopenable) == .unopenable)
    #expect(AlbumModel.badge(items[1], decodeFailure: nil) == nil)
    #expect(
      AlbumModel.statusLine(items, failures: ["photo-1": .unopenable])?.isFailure == true)
    #expect(AlbumModel.statusLine(items, failures: [:]) == nil)
  }

  @Test("an organisation's verdict on a readable source photo is no badge, only the line")
  func organisationVerdict() {
    var refused = Self.photo(2)
    refused.status = .notAcceptedByOrganisation

    #expect(AlbumModel.badge(refused, decodeFailure: nil) == nil)
    #expect(
      AlbumModel.statusLine([Self.photo(1), refused], failures: [:])?.text
        == "The organisation doesn't accept this file")
  }

  @Test("an expired item is a badge, and its line outranks a download under way")
  func expiredOutranksDownload() {
    var downloading = Self.photo(1)
    downloading.state = .downloading
    downloading.progress = 0.2
    downloading.actions = []
    downloading.status = .downloading
    var expired = Self.photo(2)
    expired.status = .expired
    expired.actions = []

    #expect(AlbumModel.badge(downloading, decodeFailure: nil) == nil)
    #expect(AlbumModel.badge(expired, decodeFailure: nil) == .expired)
    #expect(AlbumModel.statusLine([downloading, expired], failures: [:])?.text == "Expired")
  }

  @Test("a failure outranks a pending item, which is the line when nothing is worse")
  func lineRanking() {
    var pending = Self.photo(1)
    pending.status = .downloading
    var refused = Self.photo(2)
    refused.status = .unopenableByOrganisation

    #expect(AlbumModel.statusLine([pending], failures: [:])?.text == "Downloading…")
    #expect(AlbumModel.statusLine([pending, refused], failures: [:])?.isFailure == true)
  }

  // MARK: Fixtures

  private static let page = CGSize(
    width: AttachmentBubbleDefaults.tileWidth, height: AttachmentBubbleDefaults.mediaFrameHeight)
  private static let gap = NyxDimensions.attachmentAlbumGap

  static var file: AttachmentUi {
    var item = ChatFixture.attachmentUi(.available, isOwn: false, kind: .file)
    item.id = "file-1"
    item.name = "report.pdf"
    item.actions = [.export]
    item.status = nil
    return item
  }

  static func photo(_ number: Int) -> AttachmentUi {
    var item = ChatFixture.attachmentUi(.available, isOwn: false, kind: .image)
    item.id = "photo-\(number)"
    item.aspectRatio = 4.0 / 3.0
    item.actions = [.open, .export]
    item.status = nil
    return item
  }

  static func photos(_ count: Int) -> [AttachmentUi] {
    (1...count).map(photo)
  }

  static func video(_ id: String, number: Int) -> AttachmentUi {
    var item = ChatFixture.attachmentUi(.available, isOwn: false, kind: .video)
    item.id = id
    item.durationMs = 12_000
    item.actions = [.open]
    item.status = nil
    return item
  }
}

/// The real grid laid out at a phone's width, at the default and the largest text size, around
/// cells that report their frames.
@MainActor
@Suite
struct AlbumGridLayoutTests {
  private static let phone = CGSize(width: 375, height: 667)
  private static let sizes: [DynamicTypeSize] = [.large, .accessibility5]

  private func layOut(
    _ items: [AttachmentUi], at size: DynamicTypeSize, recorder: FrameRecorder
  ) {
    LayoutHost.layOut(
      AlbumGrid(items: items, onBubble: NyxPalette.dark.content) { item, cell in
        Color.clear.reportsFrame(AlbumModel.cellLabel(item.kind, cell), to: recorder)
      }
      .reportsFrame("grid", to: recorder)
      .environment(\.dynamicTypeSize, size)
      .nyxTheme(),
      size: Self.phone)
  }

  @Test("should lay four pictures out two by two inside one square, with no dots")
  func fourInASquare() {
    for size in Self.sizes {
      let recorder = FrameRecorder()
      layOut(AttachmentAlbumUiTests.photos(4), at: size, recorder: recorder)

      let cells = (1...4).compactMap { recorder.frames["Photo \($0) of 4"] }
      #expect(cells.count == 4)
      let grid = recorder.frames["grid"]
      #expect(grid?.width == AttachmentBubbleDefaults.tileWidth)
      #expect(grid?.height == AttachmentBubbleDefaults.mediaFrameHeight, "no dots, no line")
      #expect(Set(cells.map { "\($0.width)x\($0.height)" }).count == 1)
      #expect(cells[0].minY == cells[1].minY && cells[2].minY == cells[3].minY)
      #expect(cells[2].minY > cells[0].maxY - 0.5)
      #expect(recorder.frames["Photo 5 of 4"] == nil)
    }
  }

  @Test("should lay two and three pictures out beside each other, every cell inside the square")
  func twoAndThree() {
    for count in [2, 3] {
      let recorder = FrameRecorder()
      layOut(AttachmentAlbumUiTests.photos(count), at: .large, recorder: recorder)

      let grid = recorder.frames["grid"] ?? .zero
      let cells = (1...count).compactMap { recorder.frames["Photo \($0) of \(count)"] }
      #expect(cells.count == count)
      for cell in cells {
        #expect(grid.insetBy(dx: -0.5, dy: -0.5).contains(cell))
      }
      #expect(cells[1].minX >= cells[0].maxX)
    }
  }

  @Test("should keep the bubble the same height with every number of pages")
  func heightWithPages() {
    for size in Self.sizes {
      let five = FrameRecorder()
      layOut(AttachmentAlbumUiTests.photos(5), at: size, recorder: five)
      let nine = FrameRecorder()
      layOut(AttachmentAlbumUiTests.photos(9), at: size, recorder: nine)

      // The first page is the square of a single picture, numbered over all of the album
      #expect(five.frames["Photo 1 of 5"] != nil)
      #expect(nine.frames["Photo 1 of 9"] != nil)
      let fiveGrid = five.frames["grid"]
      #expect(fiveGrid?.height == nine.frames["grid"]?.height)
      // The square, then the dots under it
      #expect((fiveGrid?.height ?? 0) > AttachmentBubbleDefaults.mediaFrameHeight)
      #expect(
        (fiveGrid?.height ?? .infinity) < AttachmentBubbleDefaults.mediaFrameHeight + 40)
    }
  }
}

/// A lone picture or video keeps its own shape in the bubble: as wide as the bubble's
/// content allows and no taller than `attachmentMediaMaxHeight`, narrower at the same ratio when
/// the height bound is reached first (`fitMediaSize`). An album's cell is still a square.
@MainActor
@Suite
struct PictureFrameLayoutTests {
  private static let phone = CGSize(width: 375, height: 667)

  private func frame(of item: AttachmentUi, at size: DynamicTypeSize) -> CGRect? {
    let recorder = FrameRecorder()
    LayoutHost.layOut(
      VStack {
        if item.kind == .video {
          VideoTile(item: item, onBubble: NyxPalette.dark.content, onAction: { _, _ in })
        } else {
          ImageTile(item: item, onBubble: NyxPalette.dark.content, onAction: { _, _ in })
        }
      }
      .reportsFrame("tile", to: recorder)
      .environment(\.dynamicTypeSize, size)
      .nyxTheme(),
      size: Self.phone)
    return recorder.frames["tile"]
  }

  /// The frame of a lone picture: the full tile width when the shape allows, narrower at the
  /// same ratio when the height bound is reached first (`fitMediaSize`).
  private func expectedFrame(ratio: Float?) -> CGSize {
    fitMediaSize(
      aspectRatio: ratio, maxWidth: AttachmentBubbleDefaults.mediaWidth(edgeToEdge: false),
      maxHeight: NyxDimensions.attachmentMediaMaxHeight)
  }

  @Test("should draw a photo in its own shape within the bubble's bounds, whatever its shape")
  func photoFollowsItsShape() {
    for ratio: Float? in [4.0 / 3.0, 16.0 / 9.0, 1.0 / 3.0, 3.0, nil] {
      var item = AttachmentAlbumUiTests.photo(1)
      item.aspectRatio = ratio

      let tile = frame(of: item, at: .large)
      let expected = expectedFrame(ratio: ratio)

      #expect(abs((tile?.width ?? 0) - expected.width) < 0.5, "\(String(describing: ratio))")
      #expect(abs((tile?.height ?? 0) - expected.height) < 0.5, "\(String(describing: ratio))")
    }
  }

  @Test("should draw a very tall photo no taller than the bound, narrower at the same ratio")
  func tallPhotoIsBounded() {
    var item = AttachmentAlbumUiTests.photo(1)
    item.aspectRatio = 1.0 / 3.0

    let tile = frame(of: item, at: .large)

    #expect(tile?.height == NyxDimensions.attachmentMediaMaxHeight)
    #expect(abs((tile?.width ?? 0) - NyxDimensions.attachmentMediaMaxHeight / 3) < 0.5)
  }

  @Test("should draw a video in its own shape too, at the largest text size as well")
  func videoFollowsItsShape() {
    for size in [DynamicTypeSize.large, .accessibility5] {
      var item = AttachmentAlbumUiTests.video("clip", number: 1)
      item.aspectRatio = 16.0 / 9.0

      let tile = frame(of: item, at: size)
      let expected = expectedFrame(ratio: 16.0 / 9.0)

      #expect(abs((tile?.width ?? 0) - expected.width) < 0.5)
      #expect(abs((tile?.height ?? 0) - expected.height) < 0.5)
    }
  }

  @Test("should take the bubble's content width, square, from the bubble's own tokens")
  func squareFromBubbleTokens() {
    #expect(
      AttachmentBubbleDefaults.tileWidth
        == NyxDimensions.messageBubbleMaxWidth - NyxDimensions.messageBubblePadding * 2)
    #expect(AttachmentBubbleDefaults.mediaFrameHeight == AttachmentBubbleDefaults.tileWidth)
  }

  @Test("should lay a real album out with the file card under the grid")
  func realAlbumWithFile() {
    let recorder = FrameRecorder()
    LayoutHost.layOut(
      AttachmentItems(
        media: MediaSummary(
          items: [AttachmentAlbumUiTests.file] + AttachmentAlbumUiTests.photos(3)),
        onBubble: NyxPalette.dark.content, playback: nil, onAction: { _, _ in }
      )
      .reportsFrame("items", to: recorder)
      .nyxTheme(),
      size: Self.phone)

    let items = recorder.frames["items"]
    #expect((items?.width ?? 0) >= AttachmentBubbleDefaults.tileWidth)
    // The square, then the file card below it
    #expect((items?.height ?? 0) > AttachmentBubbleDefaults.mediaFrameHeight)
  }
}
