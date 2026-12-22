import NyxProtocol

/// What the attach sheet handed over.
public struct ClassifyPickedAttachmentsParams: Sendable, Hashable {
  /// The picked source URIs, as text, in the order picked.
  public var uris: [String]
  /// True for the photo picker, whose picks are photos or videos, a photo whose bytes say it is
  /// animated going as a file; false for the document picker, whose picks are files whatever they
  /// hold.
  public var fromPhotoPicker: Bool

  public init(uris: [String], fromPhotoPicker: Bool) {
    self.uris = uris
    self.fromPhotoPicker = fromPhotoPicker
  }
}

/// One pick the sheet decided on.
///
/// Its description leaves the name out, so a pick never leaks it into a log.
public struct ClassifiedPick: Sendable, Hashable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  /// What is sent: its kind, and `OutgoingAttachment.sentAsFile` when the decision was a `file`
  /// for a picture.
  public var item: OutgoingAttachment
  /// The provider's name for the pick, for the composer's chip only; the row reads and sanitises
  /// the name itself when it is written, and this one is never stored or logged.
  public var displayName: String?
  /// The pick's length in bytes, when the provider says.
  public var size: Int64?
  /// Whether the pick is an animated image sent as an `image`: the media editor would re-encode
  /// its first frame, so it is not editable.
  public var animated: Bool

  public init(item: OutgoingAttachment, displayName: String?, size: Int64?, animated: Bool = false)
  {
    self.item = item
    self.displayName = displayName
    self.size = size
    self.animated = animated
  }

  public var description: String {
    "ClassifiedPick(item=\(item), size=\(size.map { "\($0)" } ?? "null"))"
  }

  public var debugDescription: String { description }
}

/// The sheet's decision for each pick.
public struct ClassifiedPicks: Sendable, Hashable {
  /// The items to send, in the order picked, each with its kind.
  public var items: [ClassifiedPick]
  /// The picks whose provider says they are over the largest size any attachment has, photo picker
  /// videos aside; no item is made for them, and the composer says so.
  public var tooLarge: [String]
  /// The photo picker videos whose probe reads them longer than `MediaLimits.maxVideoDurationMs`;
  /// no item is made for them, and the composer says so.
  public var tooLong: [String]

  public init(items: [ClassifiedPick], tooLarge: [String], tooLong: [String] = []) {
    self.items = items
    self.tooLarge = tooLarge
    self.tooLong = tooLong
  }
}

/// Decides, before any row exists, what each picked source is sent as
/// (`docs/protocols/attachments.md`, "On the device").
///
/// From the photo picker, an animated GIF, WebP or PNG over `AnimatedImageTypes.maxBytes` goes as
/// a `file`, as picked, marked `OutgoingAttachment.sentAsFile`; every other pick is an `image`
/// item, which the preparer re-encodes (a still) or sanitizes (an animation under the cap), or
/// refuses when its bytes are not an image it can decode or could not be read at all. A photo
/// picker video, by its bytes or the provider's type, is a `video` item, which the preparer
/// transcodes. The bytes of a pick are never a reason to send them unchanged: only the animation
/// marks and the user's own "send as file" are (the attachments protocol, the photo picker's own
/// location redaction is not relied on). Every document picker pick is a `file`, so nothing of it
/// is read here beyond what the provider says about it.
///
/// A photo picker video longer than `MediaLimits.maxVideoDurationMs`, as the transcoder's probe
/// reads it, is refused here with "This video is too long (max 15 min)", before its row
/// exists; one the probe cannot read goes on, and the preparer refuses it.
///
/// A pick the provider reports longer than `FeaturesLimits.maxPaddedSize` could never be sent
/// (`padded_size` is never below `size`), so it is refused here with "This file is too
/// large" rather than failing in its bubble. A photo picker video is the exception: what is
/// sent is its transcoded output, whose bitrate is set to fit, so its own size refuses
/// nothing and only its length does.
public struct ClassifyPickedAttachmentsUseCase: UseCase {
  private let pickedSources: any PickedSourceRepository

  public init(pickedSources: any PickedSourceRepository) {
    self.pickedSources = pickedSources
  }

  public func callAsFunction(_ params: ClassifyPickedAttachmentsParams) async throws
    -> ClassifiedPicks
  {
    var items: [ClassifiedPick] = []
    var tooLarge: [String] = []
    var tooLong: [String] = []
    for uri in params.uris {
      if uri.isBlank { continue }
      let source = try await pickedSources.inspect(uri: uri)
      let item: OutgoingAttachment
      if !params.fromPhotoPicker {
        item = OutgoingAttachment(sourceUri: uri, kind: .file)
      } else if source.kind == .animatedImage, let size = source.size,
        size > Int64(AnimatedImageTypes.maxBytes)
      {
        item = OutgoingAttachment(sourceUri: uri, kind: .file, sentAsFile: true)
      } else if source.kind == .video {
        item = OutgoingAttachment(sourceUri: uri, kind: .video)
      } else {
        item = OutgoingAttachment(sourceUri: uri, kind: .image)
      }
      // A video is sent as its transcoded output, sized to fit, so only its length can refuse it.
      if item.kind == .video {
        if try await pickedSources.isTooLongVideo(uri: uri) {
          tooLong.append(uri)
          continue
        }
      } else if let size = source.size, size > FeaturesLimits.maxPaddedSize {
        tooLarge.append(uri)
        continue
      }
      items.append(
        ClassifiedPick(
          item: item, displayName: source.displayName, size: source.size,
          animated: source.kind == .animatedImage && item.kind == .image))
    }
    return ClassifiedPicks(items: items, tooLarge: tooLarge, tooLong: tooLong)
  }
}
