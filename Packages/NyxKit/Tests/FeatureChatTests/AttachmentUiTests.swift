import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxProtocol
import Testing
import UIKit

@testable import FeatureChat

/// The mapping behind every attachment tile (`docs/protocols/attachments.md`, "On the device"):
/// which actions each state of each kind offers on each side, what the tile says, which images it
/// asks the loader for, and the shape, waveform and progress it draws. The tile itself only draws
/// what is decided here, so this is where a wrong button or a wrong line would come from.
/// nyx-android's `AttachmentUiTest`, case for case.
@Suite
struct AttachmentUiTests {
  private static let message = "message-1"
  private static let item = "item-1"
  private static let jpeg = "image/jpeg"
  private static let png = "image/png"
  private static let mp4 = "video/mp4"
  private static let m4a = "audio/mp4"
  private static let pdf = "application/pdf"
  private static let html = "text/html"
  private static let octetStream = "application/octet-stream"

  // MARK: Receiver: image

  @Test("a remote image offers Download with its blurred thumbnail and no content")
  func remoteImage() {
    let ui = received(attachment(.image, .remote))

    #expect(ui.actions == [.download])
    #expect(ui.previewRef == .preview(Self.item))
    #expect(ui.contentRef == nil)
    #expect(ui.status == nil)
    #expect(ui.progress == nil)
  }

  @Test("a downloading image shows its progress and the stop on its ring")
  func downloadingImage() {
    let ui = received(attachment(.image, .downloading, transferredBytes: 250))

    #expect(ui.actions == [.cancelDownload])
    #expect(abs((ui.progress ?? -1) - 0.25) < 0.001)
    #expect(ui.status == .downloading)
    #expect(ui.contentRef == nil)
  }

  @Test("an available image opens the viewer and asks Coil for the content")
  func availableImage() {
    let ui = received(attachment(.image, .available))

    #expect(ui.actions == [.open])
    #expect(ui.contentRef == .item(Self.item))
    #expect(ui.previewRef == .preview(Self.item))
    #expect(ui.status == nil)
  }

  @Test("an image of an animated type is animated, and a still one is not")
  func animatedImage() {
    for (type, animated) in [
      ("image/gif", true), ("image/webp", true), ("image/apng", true), (Self.jpeg, false),
      (Self.png, false),
    ] {
      #expect(
        received(attachment(.image, .available, mediaType: type)).animated == animated, "\(type)")
    }
  }

  @Test(
    "an expired, corrupt or refused item says why it cannot be opened and offers nothing",
    arguments: [
      (TransferState.expired, AttachmentStatus.unavailable),
      (.corrupt, .corrupt),
      (.refused, .unopenable),
    ])
  func unopenableImage(state: TransferState, status: AttachmentStatus) {
    let ui = received(attachment(.image, state))

    #expect(ui.status == status)
    #expect(ui.actions.isEmpty)
    #expect(ui.contentRef == nil)
  }

  @Test("a remote video offers Download under its poster")
  func remoteVideo() {
    let ui = received(attachment(.video, .remote, mediaType: Self.mp4))

    #expect(ui.actions == [.download])
    #expect(ui.previewRef == .preview(Self.item))
    #expect(ui.contentRef == nil)
  }

  @Test("a downloading video can be opened and played progressively, or stopped")
  func downloadingVideo() {
    let ui = received(attachment(.video, .downloading, mediaType: Self.mp4, transferredBytes: 500))

    #expect(ui.actions == [.open, .cancelDownload])
    #expect(abs((ui.progress ?? -1) - 0.5) < 0.001)
  }

  @Test("an available video opens the viewer and never asks Coil for content")
  func availableVideo() {
    let ui = received(attachment(.video, .available, mediaType: Self.mp4))

    #expect(ui.actions == [.open])
    // A video has no still to decode
    #expect(ui.contentRef == nil)
    #expect(ui.previewRef == .preview(Self.item))
  }

  // MARK: Receiver: voice

  @Test("a remote voice note offers Download and no picture")
  func remoteVoice() {
    let ui = received(attachment(.voice, .remote, mediaType: Self.m4a))

    #expect(ui.actions == [.download])
    #expect(ui.previewRef == nil)
    #expect(ui.contentRef == nil)
  }

  @Test("a downloading voice note waits to be whole before it plays, and can be stopped")
  func downloadingVoice() {
    let ui = received(attachment(.voice, .downloading, mediaType: Self.m4a, transferredBytes: 100))

    #expect(ui.actions == [.cancelDownload])
    #expect(abs((ui.progress ?? -1) - 0.1) < 0.001)
  }

  @Test("an available voice note plays in place")
  func availableVoice() {
    let ui = received(attachment(.voice, .available, mediaType: Self.m4a, durationMs: 7_400))

    #expect(ui.actions == [.play])
    #expect(ui.durationMs == 7_400)
  }

  @Test("a voice note carries its waveform fitted to the tile's bars")
  func voiceWaveform() {
    let ui = received(
      attachment(.voice, .available, mediaType: Self.m4a, waveform: Array(0...99)))

    let bars = ui.waveform ?? []
    #expect(bars.count == AttachmentUi.waveformBars)
    // The loudest of the first bucket
    #expect(bars.first == 1)
    // The loudest of the last bucket
    #expect(bars.last == 99)
  }

  @Test(
    "a voice note that came with no waveform carries none, and only a voice note carries one")
  func noWaveform() {
    #expect(received(attachment(.voice, .available, mediaType: Self.m4a)).waveform == nil)
    #expect(
      received(attachment(.voice, .available, mediaType: Self.m4a, waveform: [])).waveform == nil)
    #expect(received(attachment(.image, .available, waveform: [1, 2, 3])).waveform == nil)
  }

  // MARK: Receiver: file

  @Test("a remote file offers Download and carries its name")
  func remoteFile() {
    let ui = received(
      attachment(.file, .remote, mediaType: Self.pdf, filename: "Q3 report.pdf"))

    #expect(ui.actions == [.download])
    #expect(ui.name == "Q3 report.pdf")
    #expect(ui.aspectRatio == nil)
  }

  @Test("an available file offers nothing to tap, since nothing renders documents in the app")
  func availableFile() {
    let ui = received(attachment(.file, .available, mediaType: Self.pdf))

    #expect(ui.actions.isEmpty)
    #expect(ui.status == nil)
  }

  @Test("a file whose bytes are not what it claims prints what they are")
  func fileMismatchPrintsBytes() {
    let ui = received(
      attachment(
        .file, .available, mediaType: Self.pdf, sniffedType: Self.html, matchesClaim: false,
        filename: "invoice.pdf"))

    #expect(ui.shownMediaType == Self.html)
    #expect(ui.mediaType == Self.pdf)
    // A file is a file whatever it holds
    #expect(ui.kind == .file)
    #expect(!ui.typeMismatch)
    #expect(ui.status == nil)
    #expect(ui.actions.isEmpty)
  }

  @Test("a file prints the claimed type while the bytes fit it or were not recognised")
  func filePrintsClaimed() {
    #expect(
      received(
        attachment(
          .file, .available, mediaType: Self.pdf, sniffedType: Self.pdf, matchesClaim: true)
      ).shownMediaType == Self.pdf)
    #expect(
      received(
        attachment(
          .file, .available, mediaType: Self.pdf, sniffedType: Self.octetStream, matchesClaim: nil)
      ).shownMediaType == Self.pdf)
    #expect(received(attachment(.file, .remote, mediaType: Self.pdf)).shownMediaType == Self.pdf)
  }

  @Test(
    "an outgoing picture asks for its thumbnail once preparation has stored it",
    arguments: [AttachmentKind.image, .video])
  func outgoingThumbnail(kind: AttachmentKind) {
    let preparing = sent(attachment(kind, .preparing, mediaType: mediaTypeOf(kind)))
    let encrypted = sent(attachment(kind, .encrypted, mediaType: mediaTypeOf(kind)))

    #expect(preparing.previewRef == nil)
    #expect(encrypted.previewRef == .preview(Self.item))
  }

  @Test("a preparing item says so by its kind and can be cancelled")
  func preparingItem() {
    for kind in AttachmentKind.allCases {
      let ui = sent(attachment(kind, .preparing, mediaType: mediaTypeOf(kind)))

      #expect(ui.actions == [.cancel], "\(kind)")
      #expect(ui.status == .preparing, "\(kind)")
      #expect(ui.claimedKind == kind, "\(kind)")
      // Not readable before it is encrypted
      #expect(ui.contentRef == nil, "\(kind)")
    }
  }

  @Test("an encrypted image waits to send, can be cancelled and already opens")
  func encryptedImage() {
    let ui = sent(attachment(.image, .encrypted))

    #expect(ui.actions == [.cancel, .open])
    #expect(ui.status == .waitingToSend)
    #expect(ui.contentRef == .item(Self.item))
  }

  @Test("an uploading item shows its progress and keeps its own actions")
  func uploadingItem() {
    let video = sent(attachment(.video, .uploading, mediaType: Self.mp4, transferredBytes: 800))
    let voice = sent(attachment(.voice, .uploading, mediaType: Self.m4a, transferredBytes: 800))
    let file = sent(attachment(.file, .uploading, mediaType: Self.pdf, transferredBytes: 800))

    #expect(video.actions == [.cancel, .open])
    #expect(voice.actions == [.cancel, .play])
    #expect(file.actions == [.cancel])
    for ui in [video, voice, file] {
      #expect(abs((ui.progress ?? -1) - 0.8) < 0.001)
      #expect(ui.status == .sending)
    }
  }

  @Test(
    "an uploaded item of a message still sending says nothing of its own and can still be cancelled"
  )
  func uploadedStillSending() {
    let ui = sent(attachment(.image, .uploaded), status: .sending)

    #expect(ui.actions == [.cancel, .open])
    // The message's own status glyph says it is sending
    #expect(ui.status == nil)
    #expect(ui.progress == nil)
  }

  @Test(
    "an uploaded item of a message that was sent offers no Cancel, since the descriptor has left")
  func uploadedSent() {
    for status in [MessageStatus.sent, .delivered, .read] {
      let ui = sent(attachment(.image, .uploaded), status: status)

      #expect(ui.actions == [.open], "\(status)")
      #expect(ui.status == nil, "\(status)")
    }
  }

  @Test("a failed item offers Retry and Cancel and leaves the line to the row")
  func failedItem() {
    let ui = sent(attachment(.image, .failed), status: .failed)

    #expect(ui.actions == [.retry, .cancel])
    // The row already reads Not sent
    #expect(ui.status == nil)
    // A failed preparation wrote no file
    #expect(ui.contentRef == nil)
  }

  @Test("an item expired before sending says so and offers Retry and Cancel")
  func expiredBeforeSending() {
    let ui = sent(attachment(.voice, .expiredBeforeSending, mediaType: Self.m4a), status: .failed)

    #expect(ui.actions == [.retry, .cancel])
    #expect(ui.status == .expiredBeforeSending)
  }

  @Test("the receiver's states never offer the sender's actions and the other way round")
  func sidesKeepTheirActions() {
    let receiverStates: [TransferState] = [
      .remote, .downloading, .available, .expired, .corrupt, .refused,
    ]
    let senderStates = TransferState.allCases.filter { !receiverStates.contains($0) }

    for state in receiverStates {
      let ui = received(attachment(.image, state))
      #expect(!(ui.actions.contains(.cancel) || ui.actions.contains(.retry)), "\(state)")
    }
    for state in senderStates {
      let ui = sent(attachment(.image, state))
      #expect(!(ui.actions.contains(.download) || ui.actions.contains(.cancelDownload)), "\(state)")
    }
  }

  // MARK: Sniffed against claimed

  @Test("bytes that do not fit the kind show the item as a file that does not match its type")
  func bytesDoNotFit() {
    let ui = received(attachment(.image, .available, sniffedType: Self.pdf))

    #expect(ui.typeMismatch)
    #expect(ui.kind == .file)
    #expect(ui.claimedKind == .image)
    #expect(ui.status == .typeMismatch)
    #expect(ui.actions.isEmpty)
    #expect(ui.contentRef == nil)
    #expect(ui.previewRef == nil)
  }

  @Test("bytes that fit the kind keep the item as it is")
  func bytesFit() {
    let ui = received(attachment(.image, .available, sniffedType: Self.jpeg))

    #expect(!ui.typeMismatch)
    #expect(ui.kind == .image)
    #expect(ui.actions == [.open])
  }

  @Test("fitting follows the sniffer's rule")
  func fittingRule() {
    #expect(fitsKind(.image, mediaType: Self.jpeg, sniffedType: Self.jpeg))
    #expect(fitsKind(.image, mediaType: Self.png, sniffedType: Self.png))
    // A PNG claimed as JPEG
    #expect(!fitsKind(.image, mediaType: Self.jpeg, sniffedType: Self.png))
    // An animated type is an inline image only as the format it names
    #expect(fitsKind(.image, mediaType: "image/gif", sniffedType: "image/gif"))
    #expect(fitsKind(.image, mediaType: "image/webp", sniffedType: "image/webp"))
    #expect(fitsKind(.image, mediaType: "image/apng", sniffedType: Self.png))
    #expect(!fitsKind(.image, mediaType: "image/gif", sniffedType: "image/webp"))
    #expect(!fitsKind(.image, mediaType: "image/apng", sniffedType: Self.jpeg))
    #expect(fitsKind(.video, mediaType: Self.mp4, sniffedType: Self.mp4))
    #expect(!fitsKind(.video, mediaType: Self.mp4, sniffedType: "video/quicktime"))
    #expect(fitsKind(.voice, mediaType: Self.m4a, sniffedType: Self.mp4))
    #expect(fitsKind(.voice, mediaType: Self.m4a, sniffedType: Self.m4a))
    // A voice note claiming video
    #expect(!fitsKind(.voice, mediaType: Self.mp4, sniffedType: Self.mp4))
    // A file is a file whatever it holds
    #expect(fitsKind(.file, mediaType: Self.pdf, sniffedType: Self.html))
  }

  // MARK: Shape, progress and waveform

  @Test("the aspect ratio comes from the descriptor and is held to the tile's range")
  func aspectRatio() {
    func ratio(_ width: Int?, _ height: Int?) -> Float? {
      received(attachment(.image, .remote, width: width, height: height)).aspectRatio
    }
    #expect(abs((ratio(1920, 1440) ?? 0) - 4 / 3) < 0.001)
    #expect(abs((ratio(4000, 1000) ?? 0) - AttachmentUi.maxAspectRatio) < 0.001)
    #expect(abs((ratio(1000, 4000) ?? 0) - AttachmentUi.minAspectRatio) < 0.001)
    #expect(ratio(nil, 100) == nil)
    #expect(ratio(0, 100) == nil)
  }

  @Test("progress is held to one and is zero for an item of no size")
  func progressBounds() {
    let over = received(
      attachment(.file, .downloading, mediaType: Self.pdf, transferredBytes: 1_200))
    let empty = sent(attachment(.file, .uploading, mediaType: Self.pdf, size: 0))
    #expect(abs((over.progress ?? -1) - 1) < 0.001)
    #expect(abs((empty.progress ?? -1) - 0) < 0.001)
  }

  @Test("fitting a waveform keeps every peak and fills the track from a short note")
  func fittingWaveform() {
    // The loudest of each share
    #expect(fitWaveform([0, 0, 255, 0, 0, 0, 0, 0], bars: 4) == [0, 255, 0, 0])
    // A short note is stretched
    #expect(fitWaveform([10, 200], bars: 4) == [10, 10, 200, 200])
    // Levels are held to a byte
    #expect(fitWaveform([300, -5], bars: 2) == [255, 0])
    #expect(fitWaveform([], bars: 4) == [])
    #expect(fitWaveform([1, 2], bars: 0) == [])
  }

  @Test(
    "a message can be cancelled while it is still sending, and not once it is sent or received")
  func messageCanCancel() {
    let sending = MediaSummary(
      items: [sent(attachment(.file, .uploaded, mediaType: Self.pdf), status: .sending)])
    let sentSummary = MediaSummary(
      items: [sent(attachment(.file, .uploaded, mediaType: Self.pdf), status: .sent)])
    let receivedSummary = MediaSummary(
      items: [received(attachment(.file, .remote, mediaType: Self.pdf))])

    #expect(sending.canCancel)
    #expect(!sentSummary.canCancel)
    #expect(!receivedSummary.canCancel)
  }

  // MARK: Export

  @Test(
    "a received item that is here offers the export menu of every kind where the conversation lets items out"
  )
  func exportOfEveryKind() {
    for kind in AttachmentKind.allCases {
      let ui = received(attachment(kind, .available, mediaType: mediaTypeOf(kind)), canExport: true)

      #expect(ui.actions.contains(.export), "\(kind)")
    }
    // A file card keeps no other action: its tap is the menu's
    #expect(
      received(attachment(.file, .available, mediaType: Self.pdf), canExport: true).actions
        == [.export])
    // An image keeps its viewer beside the menu
    #expect(received(attachment(.image, .available), canExport: true).actions == [.open, .export])
  }

  @Test(
    "an item whose bytes do not fit its kind still offers the export menu, as the file it shows as"
  )
  func mismatchStillExports() {
    let ui = received(
      attachment(.image, .available, sniffedType: Self.pdf, matchesClaim: false), canExport: true)

    #expect(ui.kind == .file)
    #expect(ui.actions == [.export])
  }

  @Test("no export is offered in a conversation that lets nothing out, such as a whistle")
  func noExportWhenClosed() {
    let ui = received(attachment(.file, .available, mediaType: Self.pdf), canExport: false)

    #expect(!ui.actions.contains(.export))
  }

  @Test("no export is offered for an item that is not on this device")
  func noExportWhenNotHere() {
    for state in [TransferState.remote, .downloading, .expired, .corrupt, .refused] {
      let ui = received(attachment(.video, state, mediaType: Self.mp4), canExport: true)

      #expect(!ui.actions.contains(.export), "\(state)")
    }
  }

  @Test("the export menu is offered for an item this device sent, from its encryption on")
  func exportWhenOwnSentWhole() {
    for kind in AttachmentKind.allCases {
      for state in [TransferState.encrypted, .uploading, .uploaded] {
        let ui = attachment(kind, state, mediaType: mediaTypeOf(kind)).toAttachmentUi(
          messageId: Self.message, isOwn: true, messageStatus: .sent, canExport: true)

        #expect(ui.actions.contains(.export), "\(kind) \(state)")
      }
    }
  }

  @Test("an item of our own that is available, as the note to self keeps it, opens and exports")
  func ownAvailableItemOpensAndExports() {
    let ui = attachment(.image, .available).toAttachmentUi(
      messageId: Self.message, isOwn: true, messageStatus: .sent, canExport: true)

    #expect(ui.actions == [.open, .export])
    #expect(ui.contentRef != nil)
  }

  @Test("no export is offered for an item this device sent that is not whole, or that failed")
  func noExportWhenOwnNotWhole() {
    for state in [TransferState.preparing, .failed, .expiredBeforeSending] {
      let ui = attachment(.image, state).toAttachmentUi(
        messageId: Self.message, isOwn: true, messageStatus: .sent, canExport: true)

      #expect(!ui.actions.contains(.export), "\(state)")
    }
  }

  @Test("no export is offered for an own item in a conversation that lets nothing out")
  func noExportWhenOwnAndClosed() {
    for state in [TransferState.encrypted, .uploading, .uploaded] {
      let ui = attachment(.image, state).toAttachmentUi(
        messageId: Self.message, isOwn: true, messageStatus: .sent, canExport: false)

      #expect(!ui.actions.contains(.export), "\(state)")
    }
  }

  @Test("no export is offered for a received item in a state only a sent item is whole in")
  func noExportWhenReceivedAndNotAvailable() {
    for state in [TransferState.encrypted, .uploading, .uploaded, .failed] {
      let ui = received(attachment(.image, state), canExport: true)

      #expect(!ui.actions.contains(.export), "\(state)")
    }
  }

  // MARK: Time

  @Test("playback time reads as minutes and seconds, with hours only from an hour")
  func playbackTime() {
    #expect(formatPlaybackTime(0) == "0:00")
    #expect(formatPlaybackTime(7_400) == "0:07")
    #expect(formatPlaybackTime(59_600) == "1:00")
    #expect(formatPlaybackTime(725_000) == "12:05")
    #expect(formatPlaybackTime(3_600_000) == "1:00:00")
    #expect(formatPlaybackTime(-5) == "0:00")
  }

  // MARK: Whistle threads

  @Test(
    "an organisation image takes the one fixed tile shape whatever its size, and offers only Download"
  )
  func organisationImageShape() {
    for (width, height) in [(2048, 1536), (1536, 2048), (2560, 64), (0, 0)] {
      let ui = attachment(.image, .remote, size: 2_097_152, width: width, height: height)
        .toAttachmentUi(
          messageId: Self.message, isOwn: false, messageStatus: .delivered, canExport: false,
          isWhistle: true)

      #expect(
        ui.aspectRatio == AttachmentBubbleDefaults.organisationImageAspectRatio,
        "\(width) x \(height)")
      #expect(ui.actions == [.download], "\(width) x \(height)")
    }
  }

  @Test("a downloaded organisation image opens in the viewer and offers no export")
  func organisationImageOpens() {
    let ui = attachment(.image, .available, width: 2048, height: 1536)
      .toAttachmentUi(
        messageId: Self.message, isOwn: false, messageStatus: .delivered, canExport: false,
        isWhistle: true)

    #expect(ui.actions == [.open])
    #expect(ui.contentRef == .item(Self.item))
  }

  @Test("a source's own whistle item says what the organisation's gateway reported")
  func gatewayReports() {
    let told: [(PeerFetchState, AttachmentStatus)] = [
      (.refused, .notAcceptedByOrganisation),
      (.expired, .expired),
      (.corrupt, .unopenableByOrganisation),
    ]
    for (state, status) in told {
      let ui = attachment(.file, .uploaded, mediaType: Self.pdf, peerFetchState: state)
        .toAttachmentUi(
          messageId: Self.message, isOwn: true, messageStatus: .delivered, isWhistle: true)

      #expect(ui.status == status, "\(state)")
    }
  }

  @Test("a source's own whistle item says nothing once the organisation fetched it")
  func fetchedSaysNothing() {
    let ui = attachment(.image, .uploaded, peerFetchState: .fetched)
      .toAttachmentUi(
        messageId: Self.message, isOwn: true, messageStatus: .delivered, isWhistle: true)

    #expect(ui.status == nil)
  }

  @Test(
    "a source's own whistle item says nothing before a report, and its own image keeps its shape")
  func noReportYet() {
    let ui = attachment(
      .image, .uploaded, width: 2048, height: 1024, peerFetchState: PeerFetchState.none
    )
    .toAttachmentUi(
      messageId: Self.message, isOwn: true, messageStatus: .delivered, isWhistle: true)

    #expect(ui.status == nil)
    #expect(ui.aspectRatio == 2)
  }

  @Test("a gateway report says nothing outside a whistle thread")
  func noReportOutsideWhistle() {
    let ui = attachment(.file, .uploaded, mediaType: Self.pdf, peerFetchState: .refused)
      .toAttachmentUi(
        messageId: Self.message, isOwn: true, messageStatus: .delivered, isWhistle: false)

    #expect(ui.status == nil)
  }

  // MARK: Fixtures

  /// The item as a bubble on the receiving side draws it; a received message is `delivered`.
  private func received(_ attachment: NyxDomain.Attachment, canExport: Bool = false) -> AttachmentUi
  {
    attachment.toAttachmentUi(
      messageId: Self.message, isOwn: false, messageStatus: .delivered, canExport: canExport)
  }

  /// The item as our own bubble draws it, under a message still `status`.
  private func sent(_ attachment: NyxDomain.Attachment, status: MessageStatus = .sending)
    -> AttachmentUi
  {
    attachment.toAttachmentUi(messageId: Self.message, isOwn: true, messageStatus: status)
  }

  private func attachment(
    _ kind: AttachmentKind,
    _ state: TransferState,
    mediaType: String = AttachmentUiTests.jpeg,
    sniffedType: String? = nil,
    matchesClaim: Bool? = nil,
    filename: String? = nil,
    size: Int64 = 1_000,
    width: Int? = 1600,
    height: Int? = 1200,
    durationMs: Int64? = nil,
    transferredBytes: Int64 = 0,
    waveform: [Int]? = nil,
    peerFetchState: PeerFetchState? = nil
  ) -> NyxDomain.Attachment {
    NyxDomain.Attachment(
      id: Self.item,
      index: 0,
      kind: kind,
      mediaType: mediaType,
      sniffedType: sniffedType,
      filename: filename,
      size: size,
      width: width,
      height: height,
      durationMs: durationMs,
      transferState: state,
      transferredBytes: transferredBytes,
      peerFetchState: peerFetchState,
      waveform: waveform,
      matchesClaim: matchesClaim)
  }

  private func mediaTypeOf(_ kind: AttachmentKind) -> String {
    switch kind {
    case .image: Self.jpeg
    case .video: Self.mp4
    case .voice: Self.m4a
    case .file: Self.pdf
    }
  }
}

/// What an item that is no longer on the phone says (iOS-only, as Android's `AttachmentUiTest` pins
/// the status alone): a plain "No longer available", which is not a failure, in place of the old
/// "Expired".
struct AttachmentUnavailableTextTests {
  @Test("an expired or removed item says it is no longer available, and is not a failure")
  func unavailableLine() {
    #expect(attachmentStatusText(.unavailable, kind: .image) == .attachmentStateUnavailable)
    #expect(!attachmentStatusIsFailure(.unavailable))
    #expect(L10n.string(.attachmentStateUnavailable) == "No longer available")
  }

  @Test("an organisation's expired copy keeps its own line")
  func organisationExpiredLine() {
    #expect(attachmentStatusText(.expired, kind: .file) == .attachmentStateExpired)
  }
}
