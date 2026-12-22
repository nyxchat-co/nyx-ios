/// What an attachment is: the `kind` of a descriptor item (`docs/protocols/attachments.md`,
/// "Descriptor: `navia-media/1.0/attachment`"), and an entry of a features body's `send` and
/// `receive`.
///
/// The raw value is the Kotlin name, which nyx-android stores; `wireName` is the kind as a body
/// spells it. The cases are in nyx-android's order, and kinds compare in that order, as Kotlin's
/// enum constants do, which is the order a features body lists kinds in.
public enum AttachmentKind: String, Sendable, CaseIterable, Comparable {
  /// A JPEG or PNG picture.
  case image = "IMAGE"
  /// An MP4 video.
  case video = "VIDEO"
  /// A voice note: AAC in MP4.
  case voice = "VOICE"
  /// Any other file, sent as picked.
  case file = "FILE"

  public static func < (lhs: AttachmentKind, rhs: AttachmentKind) -> Bool {
    lhs.ordinal < rhs.ordinal
  }

  /// The position of the kind in its declaration, as Kotlin's `ordinal`.
  private var ordinal: Int {
    switch self {
    case .image: 0
    case .video: 1
    case .voice: 2
    case .file: 3
    }
  }

  /// The kind's name on the wire: `AttachmentDescriptorCodec.WIRE_KINDS`.
  public var wireName: String {
    switch self {
    case .image: "image"
    case .video: "video"
    case .voice: "voice"
    case .file: "file"
    }
  }

  /// The kind `wireName` names, or nil for a name this build does not know. Case-sensitive.
  public init?(wireName: String) {
    guard let kind = Self.allCases.first(where: { $0.wireName == wireName }) else { return nil }
    self = kind
  }
}

/// What an organisation's accept says it handles (`docs/protocols/attachments.md`): the capability
/// names it lists and, when it lists `attachments1`, the kinds it sends and receives.
///
/// `features` keeps the order the names were listed in, without duplicates, so a value is always
/// written as the same text (Kotlin's `LinkedHashSet`); two values are equal when they list the
/// same names in any order, as two Kotlin sets are, and hash the same.
public struct PeerFeatures: Sendable, Hashable {
  /// The capability name for attachments v1.
  public static let attachments1 = "attachments/1"

  /// The capability names, in the order listed.
  public let features: [String]
  /// Set exactly when `features` lists `attachments1`.
  public let attachments: AttachmentCapabilities?

  /// - Precondition: `attachments` is set exactly when `features` lists `attachments1`.
  public init(features: some Sequence<String>, attachments: AttachmentCapabilities? = nil) {
    var seen = Set<String>()
    let names = features.filter { seen.insert($0).inserted }
    precondition(
      names.contains(Self.attachments1) == (attachments != nil),
      "attachments is set exactly when attachments/1 is listed"
    )
    self.features = names
    self.attachments = attachments
  }

  /// Whether this party handles the protocol and `nyx-blob-1`.
  public var supportsAttachments: Bool { features.contains(Self.attachments1) }

  public static func == (lhs: PeerFeatures, rhs: PeerFeatures) -> Bool {
    Set(lhs.features) == Set(rhs.features) && lhs.attachments == rhs.attachments
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(Set(features))
    hasher.combine(attachments)
  }
}

/// The `attachments` member of an organisation's capabilities (`docs/protocols/attachments.md`).
public struct AttachmentCapabilities: Sendable, Hashable {
  /// The kinds this party sends.
  public var send: Set<AttachmentKind>
  /// The kinds this party accepts as a receiver.
  public var receive: Set<AttachmentKind>
  /// The largest `padded_size` this party accepts as a receiver.
  public var maxBytes: Int64

  public init(send: Set<AttachmentKind>, receive: Set<AttachmentKind>, maxBytes: Int64) {
    self.send = send
    self.receive = receive
    self.maxBytes = maxBytes
  }
}

/// The limits of the capability record an organisation's accept carries
/// (`docs/protocols/attachments.md`).
public enum FeaturesLimits {
  /// The most capability names one `features` list holds.
  public static let maxNames = 32

  /// The longest capability name, in characters (Unicode scalar values).
  public static let maxNameLength = 32

  /// The largest `padded_size` any attachment has, whatever a peer's `max_bytes` says.
  public static let maxPaddedSize: Int64 = 104_857_600
}
