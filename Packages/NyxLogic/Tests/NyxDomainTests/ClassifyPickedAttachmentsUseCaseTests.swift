import NyxLogicTestSupport
import NyxProtocol
import Testing

@testable import NyxDomain

/// The attach sheet's decision for each pick (`docs/protocols/attachments.md`, "On the device"): a
/// still photo is an `image`, an animated one an `image` up to the cap and a `file` marked as sent
/// as a file above it, a photo picker pick whose bytes are something else or could not be read
/// stays an `image` for the preparer to refuse, a document is always a `file`, and a pick too
/// large to ever be sent is refused before its row exists. The provider's name and size ride along
/// for the composer's chip. nyx-android's
/// `ClassifyPickedAttachmentsUseCaseTest`.
@Suite(.timeLimit(.minutes(1)))
struct ClassifyPickedAttachmentsUseCaseTests {
  private static let photo =
    "content://media/picker/0/com.android.providers.media.photopicker/media/1000012345"
  private static let document = "content://com.android.providers.downloads.documents/document/42"
  private static let video =
    "content://media/picker/0/com.android.providers.media.photopicker/media/1000054321"

  private let pickedSources = FakePickedSourceRepository()
  private let useCase: ClassifyPickedAttachmentsUseCase

  init() {
    useCase = ClassifyPickedAttachmentsUseCase(pickedSources: pickedSources)
  }

  @Test("should send a still photo from the Photo Picker as an image, with its name and size")
  func stillPhoto() async throws {
    given([
      Self.photo: PickedSource(kind: .stillImage, size: 1_200_000, displayName: "IMG_0001.jpg")
    ])

    let classified = try await classify([Self.photo], fromPhotoPicker: true)

    #expect(
      classified.items == [
        ClassifiedPick(
          item: OutgoingAttachment(sourceUri: Self.photo, kind: .image),
          displayName: "IMG_0001.jpg", size: 1_200_000)
      ])
    #expect(classified.tooLarge.isEmpty)
  }

  @Test(
    "should send an animated image from the Photo Picker as an image up to the cap, and as a file above it"
  )
  func animatedPhoto() async throws {
    let cap = Int64(AnimatedImageTypes.maxBytes)
    let table: [(size: Int64, kind: AttachmentKind, asFile: Bool)] = [
      (300_000, .image, false), (cap, .image, false), (cap + 1, .file, true),
    ]
    for (size, kind, asFile) in table {
      given([Self.photo: PickedSource(kind: .animatedImage, size: size, displayName: "dance.gif")])

      let classified = try await classify([Self.photo], fromPhotoPicker: true)

      #expect(
        classified.items == [
          ClassifiedPick(
            item: OutgoingAttachment(sourceUri: Self.photo, kind: kind, sentAsFile: asFile),
            displayName: "dance.gif", size: size, animated: !asFile)
        ], "\(size)")
    }
  }

  @Test(
    "should keep a Photo Picker pick whose bytes are not a still image as an image, for the preparer to refuse"
  )
  func otherBytesStayAnImage() async throws {
    // A DNG, a BMP, a TIFF: not a format the preparer re-encodes, and never sent with its own bytes
    // either
    given([Self.photo: PickedSource(kind: .other, size: 24_000_000, displayName: "IMG_0002.dng")])

    let classified = try await classify([Self.photo], fromPhotoPicker: true)

    #expect(
      classified.items == [
        ClassifiedPick(
          item: OutgoingAttachment(sourceUri: Self.photo, kind: .image),
          displayName: "IMG_0002.dng", size: 24_000_000)
      ])
    #expect(classified.items.first?.item.sentAsFile == false)
  }

  @Test("should keep a Photo Picker pick that could not be read as an image, so it fails closed")
  func unreadableStaysAnImage() async throws {
    // A cloud item while offline, a provider that failed: the inspector saw nothing of it
    given([Self.photo: PickedSource(kind: .other, size: nil, displayName: nil)])

    let classified = try await classify([Self.photo], fromPhotoPicker: true)

    #expect(
      classified.items == [
        ClassifiedPick(
          item: OutgoingAttachment(sourceUri: Self.photo, kind: .image), displayName: nil,
          size: nil)
      ])
  }

  @Test("should send every document as a file, whatever its bytes say")
  func documentsAreFiles() async throws {
    // A JPEG picked through the document picker stays a file, and not one "sent as a file": the
    // user chose "Files"
    given([
      Self.document: PickedSource(kind: .stillImage, size: 1_000, displayName: "scan.jpg"),
      "\(Self.document)/2": PickedSource(
        kind: .animatedImage, size: 2_000, displayName: "loop.gif"),
    ])

    let classified = try await classify(
      [Self.document, "\(Self.document)/2"], fromPhotoPicker: false)

    #expect(
      classified.items == [
        ClassifiedPick(
          item: OutgoingAttachment(sourceUri: Self.document, kind: .file),
          displayName: "scan.jpg", size: 1_000),
        ClassifiedPick(
          item: OutgoingAttachment(sourceUri: "\(Self.document)/2", kind: .file),
          displayName: "loop.gif", size: 2_000),
      ])
  }

  @Test("should keep the order picked across kinds")
  func keepsTheOrder() async throws {
    given([
      "\(Self.photo)/1": PickedSource(kind: .animatedImage, size: 10),
      "\(Self.photo)/2": PickedSource(kind: .stillImage, size: 10),
      "\(Self.photo)/3": PickedSource(kind: .other, size: nil),
    ])

    let classified = try await classify(
      ["\(Self.photo)/1", "\(Self.photo)/2", "\(Self.photo)/3"], fromPhotoPicker: true)

    #expect(classified.items.map(\.item.kind) == [.image, .image, .image])
    #expect(classified.items.map(\.animated) == [true, false, false])
    #expect(
      classified.items.map(\.item.sourceUri) == [
        "\(Self.photo)/1", "\(Self.photo)/2", "\(Self.photo)/3",
      ])
  }

  @Test("should refuse a pick over the largest padded size and keep the rest")
  func tooLarge() async throws {
    given([
      Self.document: PickedSource(
        kind: .other, size: FeaturesLimits.maxPaddedSize + 1, displayName: "huge.zip"),
      "\(Self.document)/2": PickedSource(
        kind: .other, size: FeaturesLimits.maxPaddedSize, displayName: "fits.zip"),
    ])

    let classified = try await classify(
      [Self.document, "\(Self.document)/2"], fromPhotoPicker: false)

    #expect(classified.tooLarge == [Self.document])
    #expect(
      classified.items == [
        ClassifiedPick(
          item: OutgoingAttachment(sourceUri: "\(Self.document)/2", kind: .file),
          displayName: "fits.zip", size: FeaturesLimits.maxPaddedSize)
      ])
  }

  @Test("should send a video from the Photo Picker as a video, with its name and size")
  func video() async throws {
    given([
      Self.video: PickedSource(
        kind: .video, size: 61_700_000, displayName: "PXL_20261005_143012.mp4")
    ])

    let classified = try await classify([Self.video], fromPhotoPicker: true)

    #expect(
      classified.items == [
        ClassifiedPick(
          item: OutgoingAttachment(sourceUri: Self.video, kind: .video),
          displayName: "PXL_20261005_143012.mp4", size: 61_700_000)
      ])
    #expect(classified.items.first?.item.sentAsFile == false)
    #expect(classified.tooLong.isEmpty)
  }

  @Test("should refuse a Photo Picker video over 15 minutes before its row, and keep the rest")
  func tooLongVideo() async throws {
    given(
      [
        Self.video: PickedSource(kind: .video, size: 90_000_000, displayName: "long.mp4"),
        Self.photo: PickedSource(kind: .stillImage, size: 10),
      ], tooLong: [Self.video])

    let classified = try await classify([Self.video, Self.photo], fromPhotoPicker: true)

    #expect(classified.tooLong == [Self.video])
    #expect(classified.tooLarge.isEmpty)
    #expect(
      classified.items.map(\.item) == [OutgoingAttachment(sourceUri: Self.photo, kind: .image)])
  }

  @Test(
    "should send a Photo Picker video over the largest padded size as a video, its output being what is sent"
  )
  func largeVideo() async throws {
    given([
      Self.video: PickedSource(
        kind: .video, size: 1_500_000_000, displayName: "PXL_20261005_150000.mp4")
    ])

    let classified = try await classify([Self.video], fromPhotoPicker: true)

    #expect(
      classified.items == [
        ClassifiedPick(
          item: OutgoingAttachment(sourceUri: Self.video, kind: .video),
          displayName: "PXL_20261005_150000.mp4", size: 1_500_000_000)
      ])
    #expect(classified.tooLarge.isEmpty)
  }

  @Test(
    "should tell a Photo Picker video over the largest padded size and 15 minutes as too long, not too large"
  )
  func largeAndLongVideo() async throws {
    given(
      [Self.video: PickedSource(kind: .video, size: 2_000_000_000, displayName: "long.mp4")],
      tooLong: [Self.video])

    let classified = try await classify([Self.video], fromPhotoPicker: true)

    #expect(classified.tooLong == [Self.video])
    #expect(classified.tooLarge.isEmpty)
    #expect(classified.items.isEmpty)
  }

  @Test("should refuse a video picked as a document over the largest padded size as too large")
  func largeVideoDocument() async throws {
    given([Self.document: PickedSource(kind: .video, size: 1_500_000_000, displayName: "clip.mp4")])

    let classified = try await classify([Self.document], fromPhotoPicker: false)

    #expect(classified.tooLarge == [Self.document])
    #expect(!probed)
  }

  @Test("should refuse a Photo Picker animated image over the largest padded size as too large")
  func largeAnimatedImage() async throws {
    given([Self.photo: PickedSource(kind: .animatedImage, size: FeaturesLimits.maxPaddedSize + 1)])

    let classified = try await classify([Self.photo], fromPhotoPicker: true)

    #expect(classified.tooLarge == [Self.photo])
    #expect(classified.items.isEmpty)
  }

  @Test("should send a video picked as a document as a file, without probing it")
  func videoDocument() async throws {
    given([Self.document: PickedSource(kind: .video, size: 1_000, displayName: "clip.mp4")])

    let classified = try await classify([Self.document], fromPhotoPicker: false)

    #expect(
      classified.items.map(\.item) == [OutgoingAttachment(sourceUri: Self.document, kind: .file)])
    #expect(!probed)
  }

  @Test("should probe only the videos among Photo Picker picks")
  func probesOnlyVideos() async throws {
    given([Self.photo: PickedSource(kind: .stillImage, size: 10)])

    _ = try await classify([Self.photo], fromPhotoPicker: true)

    #expect(!probed)
  }

  @Test("should skip a blank URI without asking about it")
  func blankUris() async throws {
    let classified = try await classify(["", " "], fromPhotoPicker: true)

    #expect(classified.items.isEmpty)
    #expect(pickedSources.calls.isEmpty)
  }

  @Test("should keep the name out of a pick's string form")
  func nameOutOfTheDescription() {
    let pick = ClassifiedPick(
      item: OutgoingAttachment(sourceUri: Self.photo, kind: .image),
      displayName: "holiday-with-grandma.jpg", size: 10)

    #expect(!pick.description.contains("grandma"))
    #expect(!pick.description.contains(Self.photo))
    #expect(!String(reflecting: pick).contains("grandma"))
  }

  // MARK: Fixtures

  /// Whether any pick's length was asked after.
  private var probed: Bool {
    pickedSources.calls.contains { call in
      if case .isTooLongVideo = call { true } else { false }
    }
  }

  private func given(_ sources: [String: PickedSource], tooLong: Set<String> = []) {
    pickedSources.stub { stubs in
      stubs.inspect = { uri in
        guard let source = sources[uri] else { throw TestFailure("no source stubbed") }
        return source
      }
      stubs.isTooLongVideo = { tooLong.contains($0) }
    }
  }

  private func classify(_ uris: [String], fromPhotoPicker: Bool) async throws -> ClassifiedPicks {
    try await useCase(ClassifyPickedAttachmentsParams(uris: uris, fromPhotoPicker: fromPhotoPicker))
  }
}
