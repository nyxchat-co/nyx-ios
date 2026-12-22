import Foundation
import NyxDomain
import NyxProtocol

/// One attachment item as a tile draws it, mapped from the domain `Attachment` by
/// `Attachment.toAttachmentUi(messageId:isOwn:messageStatus:canExport:isWhistle:)`: nyx-android's
/// `AttachmentUi`. Everything the tile needs is decided here, once per list rebuild, so the view
/// only draws: which kind of tile, what it says, and which actions it offers.
///
/// It lives in the design system because the chat's bubbles and the attachment viewer draw it
/// alike, and a feature module sees no other feature module.
public struct AttachmentUi: Sendable, Hashable, Identifiable {
  public var id: String
  /// The message the item belongs to, for the message-level actions.
  public var messageId: String
  /// The kind the item is shown as: a `AttachmentKind.file` card when its bytes do not fit the
  /// kind it claims (`typeMismatch`), its own kind otherwise.
  public var kind: AttachmentKind
  /// The kind the descriptor claims.
  public var claimedKind: AttachmentKind
  /// The media type the descriptor claims.
  public var mediaType: String
  /// What the bytes were recognised as, once they were; nil before.
  public var sniffedType: String?
  /// The type a file card prints: what the bytes were recognised as when the data layer found
  /// that they are not what `mediaType` claims, the claim otherwise.
  public var shownMediaType: String
  /// The sniffed bytes do not fit the claimed kind and type, so the item shows as a file
  /// with "Content doesn't match its type".
  public var typeMismatch: Bool
  /// Width over height, for images and video, held to the bubble's range; for an organisation's
  /// image in a whistle thread, the one fixed shape every such tile has.
  public var aspectRatio: Float?
  /// Voice and video length.
  public var durationMs: Int64?
  /// The plaintext length in bytes.
  public var size: Int64
  /// The sanitised file name, files only.
  public var name: String?
  /// A voice note's levels, 0 to 255, fitted to `waveformBars` bars for the tile; nil for the
  /// other kinds, and for a voice note that came with none.
  public var waveform: [Int]?
  /// Where the item is in its pipeline.
  public var state: TransferState
  /// 0 to 1 while it uploads or downloads; nil otherwise.
  public var progress: Float?
  /// Whether this device sent the message.
  public var isOwn: Bool
  /// The thumbnail to load, images and video; shown blurred until the content is decoded, and
  /// never once it is.
  public var previewRef: AttachmentImageRef?
  /// The decoded image to load, once the item is readable on this device.
  public var contentRef: AttachmentImageRef?
  /// What the user may do with the item in this state.
  public var actions: Set<AttachmentAction>
  /// The line the tile says about this state, or nil when the state speaks for itself.
  public var status: AttachmentStatus?
  /// Whether `contentRef` is an animated image, which the tile plays in place and the viewer plays
  /// full screen; false for a still.
  public var animated: Bool

  public init(
    id: String,
    messageId: String,
    kind: AttachmentKind,
    claimedKind: AttachmentKind,
    mediaType: String,
    sniffedType: String?,
    shownMediaType: String,
    typeMismatch: Bool,
    aspectRatio: Float?,
    durationMs: Int64?,
    size: Int64,
    name: String?,
    waveform: [Int]?,
    state: TransferState,
    progress: Float?,
    isOwn: Bool,
    previewRef: AttachmentImageRef?,
    contentRef: AttachmentImageRef?,
    actions: Set<AttachmentAction>,
    status: AttachmentStatus?,
    animated: Bool = false
  ) {
    self.id = id
    self.messageId = messageId
    self.kind = kind
    self.claimedKind = claimedKind
    self.mediaType = mediaType
    self.sniffedType = sniffedType
    self.shownMediaType = shownMediaType
    self.typeMismatch = typeMismatch
    self.aspectRatio = aspectRatio
    self.durationMs = durationMs
    self.size = size
    self.name = name
    self.waveform = waveform
    self.state = state
    self.progress = progress
    self.isOwn = isOwn
    self.previewRef = previewRef
    self.contentRef = contentRef
    self.actions = actions
    self.status = status
    self.animated = animated
  }

  /// The widest picture a tile shows at its own shape; wider ones are cropped to it:
  /// `MAX_ASPECT_RATIO`.
  public static let maxAspectRatio: Float = 2

  /// The tallest picture a tile shows at its own shape; taller ones are cropped to it:
  /// `MIN_ASPECT_RATIO`.
  public static let minAspectRatio: Float = 0.5

  /// How many bars a voice tile draws: at 3 pt a bar on a 200 pt track, a 5 pt pitch:
  /// `WAVEFORM_BARS`.
  public static let waveformBars = 40

  /// The loudest level a waveform byte holds: `MAX_LEVEL`.
  public static let maxLevel = 255
}

/// What a tap or a long press on an attachment tile, or on the affordance under its bubble, does:
/// nyx-android's `AttachmentAction`. The raw value is the Kotlin name.
public enum AttachmentAction: String, Sendable, Hashable, CaseIterable {
  /// Fetch a received item the automatic downloads left alone.
  case download = "DOWNLOAD"
  /// Stop a received item's download where it is, keeping what landed for a later tap.
  case cancelDownload = "CANCEL_DOWNLOAD"
  /// Stop sending the message and delete it, blobs first.
  case cancel = "CANCEL"
  /// Send the failed message again.
  case retry = "RETRY"
  /// Open the viewer on an image or a video.
  case open = "OPEN"
  /// Play or pause a voice note in place.
  case play = "PLAY"
  /// Raise the export menu of a received item that is on this device: "Open with",
  /// "Share" and "Save to device", as far as the item offers them.
  case export = "EXPORT"
}

/// The line a tile says about its state; the view resolves each to its string:
/// nyx-android's `AttachmentStatus`. The raw value is the Kotlin name.
public enum AttachmentStatus: String, Sendable, Hashable, CaseIterable {
  case preparing = "PREPARING"
  case waitingToSend = "WAITING_TO_SEND"
  case sending = "SENDING"
  case downloading = "DOWNLOADING"
  /// A whistle source's item the gateway reported expired: "Expired".
  case expired = "EXPIRED"
  /// An item whose blob the mediator dropped before it was downloaded, or that Settings > Storage
  /// took off the phone (`TransferState.expired` is both): "No longer available".
  case unavailable = "UNAVAILABLE"
  case expiredBeforeSending = "EXPIRED_BEFORE_SENDING"
  case corrupt = "CORRUPT"
  case unopenable = "UNOPENABLE"
  case typeMismatch = "TYPE_MISMATCH"
  /// A whistle source's item the organisation refused: "The organisation doesn't
  /// accept this file".
  case notAcceptedByOrganisation = "NOT_ACCEPTED_BY_ORGANISATION"
  /// A whistle source's item whose download failed at the gateway: "Couldn't be
  /// opened by the organisation".
  case unopenableByOrganisation = "UNOPENABLE_BY_ORGANISATION"
}

extension AttachmentStatus {
  /// A state whose bytes will not come right: the cell of an album carries a badge for it, and the
  /// album's line ranks it over a pending one. An organisation's verdict on a source's own item is
  /// not one, since the photo is still readable here; the line says it, the cell stays as it is.
  public var isTerminal: Bool {
    switch self {
    case .corrupt, .unopenable, .typeMismatch, .expired, .unavailable, .expiredBeforeSending:
      true
    default: false
    }
  }
}

extension AttachmentUi {
  /// Pictures and videos are what an album gathers and the viewer pages over; a type mismatch has
  /// already turned its item into a file.
  public var isVisual: Bool { kind == .image || kind == .video }
}

extension Attachment {
  /// Maps a message's item to what its tile draws.
  ///
  /// - Parameters:
  ///   - messageId: the message the item belongs to, for the message-level actions.
  ///   - isOwn: whether this device sent the message: the sender's states and the receiver's never
  ///     mix on one item, but the actions differ by side.
  ///   - messageStatus: the message's own status: a send is cancellable only while the message is
  ///     `sending` or `failed`, whatever its items say, since a descriptor that left cannot be
  ///     taken back.
  ///   - canExport: whether the conversation lets items out of the app at all: a direct or group
  ///     conversation that has loaded, never a whistle thread. False offers no export.
  ///   - isWhistle: whether the message is in a whistle thread: an image the organisation sent
  ///     there takes the one fixed tile shape whatever its size, and the source's own items
  ///     say what the gateway reported about them.
  public func toAttachmentUi(
    messageId: String,
    isOwn: Bool,
    messageStatus: MessageStatus,
    canExport: Bool = false,
    isWhistle: Bool = false
  ) -> AttachmentUi {
    let mismatch =
      sniffedType.map { !fitsKind(kind, mediaType: mediaType, sniffedType: $0) } ?? false
    let shownKind: AttachmentKind = mismatch ? .file : kind
    let hasPicture = shownKind == .image || shownKind == .video
    let organisationImage = isWhistle && !isOwn && shownKind == .image
    let readable = !mismatch && isReadable(transferState, isOwn: isOwn)
    let cancellable = isOwn && (messageStatus == .sending || messageStatus == .failed)
    let aspectRatio: Float? =
      if organisationImage {
        AttachmentBubbleDefaults.organisationImageAspectRatio
      } else if hasPicture {
        attachmentAspectRatio(width: width, height: height)
      } else {
        nil
      }
    let shownWaveform: [Int]? =
      if shownKind == .voice, let waveform, !waveform.isEmpty {
        fitWaveform(waveform, bars: AttachmentUi.waveformBars)
      } else {
        nil
      }
    // An image decodes from the whole object only; a video is the one kind that opens while it
    // grows
    let contentRef: AttachmentImageRef? =
      shownKind == .image && readable && transferState != .downloading ? .item(id) : nil
    return AttachmentUi(
      id: id,
      messageId: messageId,
      kind: shownKind,
      claimedKind: kind,
      mediaType: mediaType,
      sniffedType: sniffedType,
      shownMediaType: matchesClaim == false ? (sniffedType ?? mediaType) : mediaType,
      typeMismatch: mismatch,
      aspectRatio: aspectRatio,
      durationMs: durationMs,
      size: size,
      name: filename,
      waveform: shownWaveform,
      state: transferState,
      progress: transferProgress(transferState, transferredBytes: transferredBytes, size: size),
      isOwn: isOwn,
      // The thumbnail is stored when preparation ends; a request made before then fails and is not
      // made again
      previewRef: hasPicture && transferState != .preparing ? .preview(id) : nil,
      contentRef: contentRef,
      actions: attachmentActions(
        kind: shownKind, state: transferState, isOwn: isOwn, cancellable: cancellable,
        readable: readable
      ).union(exportActions(state: transferState, isOwn: isOwn, canExport: canExport)),
      status: mismatch
        ? .typeMismatch
        : organisationStatus(peerFetchState, ownWhistleItem: isWhistle && isOwn)
          ?? attachmentStatus(transferState),
      animated: shownKind == .image && AnimatedImageTypes.isAnimated(mediaType)
    )
  }
}

/// Whether a message was sent by us: nyx-android's `isOwnMessage`, which the chat's rows and the
/// attachment viewer both decide the side of an item by.
///
/// `senderId` is a DID, so the only correct comparison is against our own DID in this
/// conversation, by UTF-16 code units as Kotlin compares. Comparing it against `User.id`, a local
/// `user_<timestamp>`, matches nothing and silently classifies every message, ours included, as
/// someone else's.
public func isOwnMessage(senderId: String, currentUserDid: String?) -> Bool {
  guard let currentUserDid else { return false }
  return KotlinText.equals(senderId, currentUserDid)
}

/// Whether bytes sniffed as `sniffedType` may be shown as `kind` while claiming `mediaType`: an
/// image only as the JPEG or PNG it claims, a video only as MP4, a voice note only as MP4 or M4A. A
/// file is a file whatever it holds. An animated type (`AnimatedImageTypes`) fits its own GIF, WebP or PNG. The same rule the data layer's sniffer applies before anything
/// decodes, repeated here on the media types the row carries, so the tile shows the item as the
/// data layer would open it.
public func fitsKind(_ kind: AttachmentKind, mediaType: String, sniffedType: String) -> Bool {
  switch kind {
  case .image:
    ((sniffedType == jpegType || sniffedType == pngType) && mediaType == sniffedType)
      || AnimatedImageTypes.sniffedType(of: mediaType) == sniffedType
  case .video: sniffedType == mp4Type && mediaType == mp4Type
  case .voice: (sniffedType == mp4Type || sniffedType == m4aType) && mediaType == m4aType
  case .file: true
  }
}

/// `levels` fitted to exactly `bars` bars: bar `i` is the loudest of the levels from `i · n / bars`
/// up to `(i + 1) · n / bars`, so a short peak is never lost when there are more levels than bars,
/// and a level is repeated when there are fewer, so a short note still fills the track. Empty for
/// no levels.
public func fitWaveform(_ levels: [Int], bars: Int) -> [Int] {
  guard !levels.isEmpty, bars > 0 else { return [] }
  let count = levels.count
  return (0..<bars).map { bar in
    let from = bar * count / bars
    let to = max(from + 1, (bar + 1) * count / bars)
    var loudest = 0
    for index in from..<to {
      loudest = max(loudest, min(max(levels[index], 0), AttachmentUi.maxLevel))
    }
    return loudest
  }
}

/// `m:ss`, or `h:mm:ss` from an hour, for a voice note's or a video's time: nyx-android's
/// `formatPlaybackTime`, which the camera's recording time uses too.
public func formatPlaybackTime(_ ms: Int64) -> String {
  let totalSeconds = (max(ms, 0) + 500) / 1_000
  let hours = totalSeconds / 3_600
  let minutes = totalSeconds % 3_600 / 60
  let seconds = totalSeconds % 60
  return hours > 0
    ? String(format: "%lld:%02lld:%02lld", hours, minutes, seconds)
    : String(format: "%lld:%02lld", minutes, seconds)
}

/// Whether the item's object can be opened on this device: a received item once verified, a video
/// while it still downloads, and a sent item from its encryption on.
/// An item of ours that is `available` is one the note to self kept: it is here and
/// verified, as a received one is. A failed send is left out: a preparation that failed wrote no file, and the row does not say
/// which failure it was.
private func isReadable(_ state: TransferState, isOwn: Bool) -> Bool {
  switch state {
  case .available: true
  case .downloading: !isOwn
  case .encrypted, .uploading, .uploaded: isOwn
  default: false
  }
}

/// The actions `state` allows on each side: the sender's Cancel while the message can still be
/// cancelled (`cancellable`) and Retry on a failure; the receiver's Download on an item that is not
/// here and the stop on one that is coming; and, when the object is `readable`, what opens or
/// plays.
private func attachmentActions(
  kind: AttachmentKind, state: TransferState, isOwn: Bool, cancellable: Bool, readable: Bool
) -> Set<AttachmentAction> {
  var actions: Set<AttachmentAction> = []
  if isOwn {
    switch state {
    case .preparing, .encrypted, .uploading, .uploaded:
      if cancellable { actions.insert(.cancel) }
    case .failed, .expiredBeforeSending:
      actions.insert(.retry)
      if cancellable { actions.insert(.cancel) }
    default: break
    }
  } else {
    switch state {
    case .remote: actions.insert(.download)
    case .downloading: actions.insert(.cancelDownload)
    default: break
    }
  }
  if readable {
    switch kind {
    case .image: if state != .downloading { actions.insert(.open) }
    case .video: actions.insert(.open)
    // A voice note is downloaded whole first: nothing plays while it downloads.
    case .voice: if state != .downloading { actions.insert(.play) }
    // Nothing renders documents in the app: a file card's tap raises its export menu.
    case .file: break
    }
  }
  return actions
}

/// `AttachmentAction.export` for an item whose file holds its whole object, in a conversation that
/// lets items out (`canExport`): a received item once verified, and an item of ours from its
/// encryption on, so a file we sent can be saved again; nothing for one not here, one that failed,
/// or a whistle. What the menu then offers is the export use case's to say, from the item's
/// bytes.
private func exportActions(state: TransferState, isOwn: Bool, canExport: Bool) -> Set<
  AttachmentAction
> {
  canExport && (state == .available || (isOwn && sentWholeStates.contains(state))) ? [.export] : []
}

/// The states of an item we sent whose file holds the whole object under its key and is not a
/// failed send.
private let sentWholeStates: Set<TransferState> = [.encrypted, .uploading, .uploaded]

/// The attachments protocol line for `state`, or nil where the tile shows the state another way: a
/// progress ring while bytes move, the Download control for a remote item, nothing for one that is
/// here. A failed send says nothing on the item: its row reads "Not sent", and the reason the
/// transfer layer knows goes under the bubble.
private func attachmentStatus(_ state: TransferState) -> AttachmentStatus? {
  switch state {
  case .preparing: .preparing
  case .encrypted: .waitingToSend
  case .uploading: .sending
  case .downloading: .downloading
  case .expired: .unavailable
  case .expiredBeforeSending: .expiredBeforeSending
  case .corrupt: .corrupt
  case .refused: .unopenable
  case .uploaded, .failed, .remote, .available: nil
  }
}

/// What the gateway reported about a whistle source's own item, on
/// `ownWhistleItem` only, and only when something went wrong: "The organisation doesn't accept this
/// file", "Expired" and "Couldn't be opened by the organisation". A fetched item says nothing,
/// like a delivered message (no receipts in the conversation); nil before any report too, and on
/// every other item.
private func organisationStatus(_ state: PeerFetchState?, ownWhistleItem: Bool)
  -> AttachmentStatus?
{
  guard ownWhistleItem, let state else { return nil }
  switch state {
  case .refused: return .notAcceptedByOrganisation
  case .expired: return .expired
  case .corrupt: return .unopenableByOrganisation
  case .fetched, .none: return nil
  }
}

/// `value` held to 0 through 1, and 0 for NaN: Swift's `min` and `max` pass a NaN through, which a
/// 0 / 0 fraction would otherwise carry into a frame or an accessibility value.
public func unitFraction<T: BinaryFloatingPoint>(_ value: T) -> T {
  value.isNaN ? 0 : min(max(value, 0), 1)
}

/// `part` over `whole` as a fraction from 0 to 1; 0 when `whole` is not a positive, finite number.
public func unitFraction<T: BinaryFloatingPoint>(_ part: T, over whole: T) -> T {
  guard whole > 0, whole.isFinite else { return 0 }
  return unitFraction(part / whole)
}

/// 0 to 1 of the bytes moved, while they move; the ciphertext runs a little past the size, so it
/// is held to 1.
private func transferProgress(_ state: TransferState, transferredBytes: Int64, size: Int64)
  -> Float?
{
  guard state == .uploading || state == .downloading else { return nil }
  return unitFraction(Float(transferredBytes), over: Float(size))
}

/// Width over height from the descriptor's hints, held to the range a tile can show: a panorama is
/// cut to `AttachmentUi.maxAspectRatio` and a tall screenshot to `AttachmentUi.minAspectRatio`. Nil
/// without both sides, which falls back to the tile's default shape.
private func attachmentAspectRatio(width: Int?, height: Int?) -> Float? {
  guard let width, let height, width > 0, height > 0 else { return nil }
  return min(
    max(Float(width) / Float(height), AttachmentUi.minAspectRatio), AttachmentUi.maxAspectRatio)
}

private let jpegType = "image/jpeg"
private let pngType = "image/png"
private let mp4Type = "video/mp4"
private let m4aType = "audio/mp4"
