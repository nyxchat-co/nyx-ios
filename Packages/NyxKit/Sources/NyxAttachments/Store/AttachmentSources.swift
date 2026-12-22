import Foundation
import NyxBlobCrypto
import NyxProtocol

/// What a provider says about a picked item before it is read: each member is nil when the
/// provider says nothing about it.
///
/// Its description leaves out the name.
public struct SourceDescription: Sendable, Equatable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  public let displayName: String?
  public let mediaType: String?
  public let size: Int64?

  public init(displayName: String?, mediaType: String?, size: Int64?) {
    self.displayName = displayName
    self.mediaType = mediaType
    self.size = size
  }

  public var description: String {
    "SourceDescription(mediaType=\(mediaType ?? "null"), size=\(size.map(String.init) ?? "null"))"
  }

  public var debugDescription: String { description }
}

/// The source of an item can no longer be read: its grant is gone, or so is the item. It carries
/// no cause, since a provider's message can quote the URI. The port of nyx-android's
/// `SourceGoneException`; the description is its message.
public struct SourceGoneError: Error, Equatable, Sendable, CustomStringConvertible {
  public init() {}

  public var description: String { "Source no longer available" }
}

/// The picked items an attachment is prepared from (`docs/protocols/attachments.md`, "On the
/// device"), each addressed by a source URI string: the port of nyx-android's `AttachmentSources`
/// interface.
///
/// A source may keep its grant across process deaths (`keepGrant`) or hold it for this process
/// only, in which case an item picked that way must be prepared in the same process, and fails as
/// "Source no longer available" otherwise. No URI reaches a log or an error's description.
public protocol AttachmentSources: Sendable {
  /// Keeps a read grant on `uri` across process deaths where the source offers one; false where
  /// it does not.
  func keepGrant(_ uri: String) -> Bool

  /// Gives back the grant `keepGrant` kept, once the item is encrypted. Does nothing when none
  /// was kept.
  func releaseGrant(_ uri: String)

  /// Whether this app still holds a read grant on `uri`, kept or for this process only.
  func isGranted(_ uri: String) -> Bool

  /// What the source says about `uri`; all nil when it says nothing or cannot be asked.
  func describe(_ uri: String) -> SourceDescription

  /// The size a picture or video of `kind` at `uri` is shown at, its orientation applied; nil for
  /// any other kind, and where the source does not say. Only the header is read, so it is cheap
  /// enough to size a bubble before the item is prepared.
  func shownSize(_ uri: String, kind: AttachmentKind) async -> ShownSize?

  /// Opens `uri` for reading, from its first byte.
  ///
  /// - Throws: `SourceGoneError` when the grant is gone or the item no longer exists; another
  ///   error when the source fails otherwise.
  func open(_ uri: String) throws -> any BlobByteSource
}

extension AttachmentSources {
  /// A source that does not say what its items are shown at.
  public func shownSize(_ uri: String, kind: AttachmentKind) async -> ShownSize? { nil }
}
