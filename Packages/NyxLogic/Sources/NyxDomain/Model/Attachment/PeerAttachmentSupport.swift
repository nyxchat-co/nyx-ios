public import NyxProtocol

/// What a whistle thread's organisation record says about sending it an attachment
/// (`docs/protocols/attachments.md`, "What a sender may attach").
public enum PeerAttachmentSupport: Sendable, Hashable {
  /// Nothing usable is stored: the record has not arrived.
  case unknown

  /// The record does not list `PeerFeatures.attachments1`.
  case unsupported

  /// The organisation handles attachments and receives the kinds in `receive`, up to `maxBytes`.
  case supported(receive: Set<AttachmentKind>, maxBytes: Int64)

  /// Whether an item of `kind` whose `padded_size` is `paddedSize` may be sent to this peer: it
  /// handles attachments, the kind is in its `receive` and the size is at most its `max_bytes`. A
  /// `max_bytes` above `FeaturesLimits.maxPaddedSize` counts as that limit, the largest
  /// `padded_size` there is.
  public func accepts(_ kind: AttachmentKind, paddedSize: Int64) -> Bool {
    guard case .supported(let receive, let maxBytes) = self else { return false }
    // Two comparisons rather than a range: a negative `max_bytes` makes Kotlin's range empty, and
    // would make a Swift range trap
    return receive.contains(kind) && paddedSize >= 0
      && paddedSize <= min(maxBytes, FeaturesLimits.maxPaddedSize)
  }
}
