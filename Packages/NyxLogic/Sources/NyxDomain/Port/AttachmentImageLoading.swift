import CoreGraphics
import Foundation

/// Loads the images of attachment items for the UI (`docs/protocols/attachments.md`, "On the
/// device"): the role Coil's `AttachmentImageFetcher` and its memory cache play on Android.
///
/// A request names an item by `AttachmentImageRef` and nothing else; the loader looks the item up
/// when the request runs and reads it under the session check: an item from its file, whose whole
/// object is on this device, decrypted chunk by chunk and never into a file; a preview from the
/// thumbnail stored with the descriptor. Only a JPEG or a PNG of the `image` kind is decoded.
/// Decoded images are cached in memory only, and the app lock clears them (`clearMemoryCache()`).
public protocol AttachmentImageLoading: Sendable {
  /// The image `ref` names, decoded to at most `maxPixelSize` pixels on its longer side.
  ///
  /// - Throws: `AttachmentViewError` with the reason the image is not there.
  func image(for ref: AttachmentImageRef, maxPixelSize: Int) async throws -> CGImage

  /// The bytes of the animated item `ref` names, rewritten by the sanitizer and checked against the
  /// item's claimed type, for ImageIO to play. Unlike a still, an animation is decoded in the app's
  /// own process: the hardened decoder returns pixels, not frames.
  ///
  /// - Throws: `AttachmentViewError` with the reason the animation is not there.
  func animation(for ref: AttachmentImageRef) async throws -> Data

  /// Drops every decoded image held in memory.
  func clearMemoryCache()
}

/// Why an attachment could not be shown or played (`docs/protocols/attachments.md`, "On the
/// device"): Android's `AttachmentViewException`. The UI shows each one as "Couldn't be opened",
/// except `Reason.typeMismatch`, for which the item shows as a file with "Content doesn't match its
/// type".
///
/// Its description is the reason's name, and the decoder's answer after it for
/// `Reason.undecodable` (`UNDECODABLE: REFUSED_FORMAT`), as Android's message is: no id, path, key
/// or byte of the item.
public struct AttachmentViewError: Error, Sendable, Hashable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  public var reason: Reason
  /// What the hardened decoder answered, for `Reason.undecodable`.
  public var decodeFailure: DecodeFailure?

  public init(_ reason: Reason, decodeFailure: DecodeFailure? = nil) {
    self.reason = reason
    self.decodeFailure = decodeFailure
  }

  /// The reasons. The raw value is the Kotlin name.
  public enum Reason: String, Sendable, Hashable, CaseIterable {
    /// The session is locked or closed: nothing is read until the next PIN.
    case sessionClosed = "SESSION_CLOSED"
    /// No such item, or no file where its row says.
    case missing = "MISSING"
    /// The item's object is not on this device: not downloaded, or expired, corrupt or refused.
    case notAvailable = "NOT_AVAILABLE"
    /// The item is not of a kind this view shows, or its bytes do not fit its kind and claimed
    /// type.
    case typeMismatch = "TYPE_MISMATCH"
    /// A chunk, or the header, did not open under the item's key.
    case corrupt = "CORRUPT"
    /// A download stopped growing before the bytes a read asked for landed.
    case stalled = "STALLED"
    /// The decoder returned no pixels; `decodeFailure` says why.
    case undecodable = "UNDECODABLE"
  }

  public var description: String {
    decodeFailure.map { "\(reason.rawValue): \($0.rawValue)" } ?? reason.rawValue
  }

  public var debugDescription: String { description }
}

/// Why an image did not decode (`docs/protocols/attachments.md`, "On the device"): nyx-android's
/// `DecodeFailure`, less the three that only a decoder in another process can give (`BAD_REPLY`,
/// `SERVICE_DIED`, `UNAVAILABLE`), since iOS decodes in the app's own process (docs/parity.md,
/// Image decoder isolation). The UI shows every one of them as "Couldn't be opened". The raw value
/// is the Kotlin name.
public enum DecodeFailure: String, Sendable, Hashable, CaseIterable {
  /// Not the JPEG or PNG it was sent as, or a thumbnail that is not JPEG.
  case refusedFormat = "REFUSED_FORMAT"
  /// More encoded bytes than its kind allows.
  case refusedSize = "REFUSED_SIZE"
  /// A header naming more than 16 384 px on a side or 50 MP, or more than 128 px for a thumbnail.
  case refusedDimensions = "REFUSED_DIMENSIONS"
  /// The platform decoder could not decode the bytes.
  case undecodable = "UNDECODABLE"
  /// A target outside 1...16 384 px per side or over 50 MP.
  case badRequest = "BAD_REQUEST"
  /// No decoded image within 5 seconds.
  case timeout = "TIMEOUT"
}
