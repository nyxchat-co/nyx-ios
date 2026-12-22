/// The rule of the protocol a features body broke. It names a member, never its value.
public enum FeaturesRejection: Sendable, Equatable {
  /// `features` is missing, not an array, or holds more than 32 entries.
  case features
  /// An entry of `features` is not a string of 1 to 32 characters.
  case name
  /// `attachments/1` is listed and `attachments` is not an object.
  case attachments
  /// `send` or `receive` is missing, not an array, or holds something other than a string.
  case kinds
  /// `max_bytes` is missing or not a JSON integer of at least 0.
  case maxBytes
}

/// What `PeerFeaturesCodec.parse` made of a body.
public enum PeerFeaturesParseResult: Sendable, Equatable {
  case valid(PeerFeatures)
  /// The accept's capabilities read as none.
  case invalid(FeaturesRejection)
}

/// Validates the `features` and `attachments` members of an organisation's accept
/// (`docs/protocols/attachments.md`, "What a whistle organisation takes").
///
/// Readings this code takes where the protocol leaves room, as nyx-android takes them:
/// - A member that is JSON `null` is read as absent, as in `AttachmentDescriptorCodec`.
/// - A name's length counts Unicode scalar values, and a name has at least one.
/// - A `send` or `receive` entry naming a kind this build does not know is skipped and the message
///   kept, so a newer peer does not read as having no features. An entry that is not a string
///   fails.
/// - `max_bytes` must be a JSON integer that fits an `Int64`; a value above the largest
///   `padded_size` is kept as sent and held to that size where it is used.
/// - `attachments` is read only when `attachments/1` is listed; otherwise it is an unknown member.
public enum PeerFeaturesCodec {
  /// Validates the members of a body. Anything unexpected is `.invalid`.
  public static func parse(_ body: JSONObject) -> PeerFeaturesParseResult {
    guard let names = optional(body, "features")?.arrayValue, names.count <= FeaturesLimits.maxNames
    else { return .invalid(.features) }

    var features: [String] = []
    for name in names {
      guard let name = name?.stringValue,
        (1...FeaturesLimits.maxNameLength).contains(name.unicodeScalars.count)
      else { return .invalid(.name) }
      features.append(name)
    }

    guard features.contains(PeerFeatures.attachments1) else {
      return .valid(PeerFeatures(features: features))
    }

    guard let attachments = optional(body, "attachments")?.objectValue else {
      return .invalid(.attachments)
    }
    guard let send = kinds(attachments, "send"), let receive = kinds(attachments, "receive") else {
      return .invalid(.kinds)
    }
    guard let maxBytes = optional(attachments, "max_bytes")?.integerValue, maxBytes >= 0 else {
      return .invalid(.maxBytes)
    }
    return .valid(
      PeerFeatures(
        features: features,
        attachments: AttachmentCapabilities(send: send, receive: receive, maxBytes: maxBytes)
      )
    )
  }

  /// The kinds named in the array `name`, skipping names this build does not know; nil when it is
  /// not an array of strings.
  private static func kinds(_ object: JSONObject, _ name: String) -> Set<AttachmentKind>? {
    guard let entries = optional(object, name)?.arrayValue else { return nil }
    var kinds = Set<AttachmentKind>()
    for entry in entries {
      guard let entry = entry?.stringValue else { return nil }
      if let kind = AttachmentKind(wireName: entry) { kinds.insert(kind) }
    }
    return kinds
  }

  /// The member `name`, with JSON `null` read as absent.
  private static func optional(_ object: JSONObject, _ name: String) -> JSONValue? {
    object[name]?.nonNull
  }
}

/// What this build takes as a receiver of attachments (`docs/protocols/attachments.md`).
public enum OwnFeatures {
  /// The kinds this build takes as a receiver: a received item of any other kind is
  /// stored as `REFUSED`.
  public static let receive = Set(AttachmentKind.allCases)
}
