/// A blob transport of `docs/protocols/attachments.md`, "Mediator control frames and transport", by
/// the name a grant request lists it under (`transports`) and a grant names it by (`transport`):
/// the port of nyx-android's `data/attachments/transfer/BlobTarget.kt`. The raw value is the name
/// on the wire.
public enum BlobTransport: String, Sendable, Hashable, CaseIterable {
  /// `/blob/v1/{handle}` on the pinned mediator origin: every transfer.
  case relay

  /// The name on the wire.
  public var wire: String { rawValue }

  /// The transport named exactly `name`, code unit for code unit, or nil for any other value.
  public static func fromWire(_ name: String?) -> BlobTransport? {
    guard let name else { return nil }
    return allCases.first { $0.rawValue.utf16.elementsEqual(name.utf16) }
  }
}

/// Where one granted transfer goes, as a grant names it (`docs/protocols/attachments.md`, "Mediator
/// control frames and transport").
///
/// Each value is a capability: a relay handle with its token lets anyone holding them read or
/// write the object on the mediator. So its description names the transport only, its mirror shows
/// nothing of it, and no log line, error or state dump carries the handle or the token.
public enum BlobTarget: Sendable, CustomStringConvertible, CustomDebugStringConvertible,
  CustomReflectable
{
  /// A `relay` grant: the per-grant `handle` of `/blob/v1/{handle}`, 22 characters of base64url,
  /// from which the URL is built on the pinned mediator origin (`BlobUrlPolicy.relayUrl(_:)`),
  /// never taken from the grant; and the bearer `token`, base64url of 32 bytes, which travels only
  /// in the `Authorization` header, never in a URL.
  case relay(handle: String, token: String)

  public var transport: BlobTransport {
    switch self {
    case .relay: .relay
    }
  }

  public var description: String {
    switch self {
    case .relay: "BlobTarget.Relay"
    }
  }

  public var debugDescription: String { description }

  public var customMirror: Mirror { Mirror(self, children: [:], displayStyle: .enum) }
}
