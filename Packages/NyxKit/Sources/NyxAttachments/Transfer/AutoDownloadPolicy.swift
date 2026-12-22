import NyxDomain
import NyxProtocol

/// The network a download would run on, as automatic downloads see it
/// (`docs/protocols/attachments.md`, "On the device"). The raw value is the Kotlin name.
public enum DownloadNetwork: String, Sendable, Hashable, CaseIterable {
  /// No network, or one the system blocks for this app.
  case none = "NONE"

  /// Cellular, a personal hotspot, or any network in Low Data Mode: on iOS the path the system
  /// marks expensive or constrained, where Android goes by a network not marked unmetered.
  case metered = "METERED"

  /// Wi-Fi or Ethernet that is neither expensive nor constrained.
  case unmetered = "UNMETERED"
}

/// What the policy says of one item now. The raw value is the Kotlin name.
public enum AutoDownloadDecision: String, Sendable, Hashable, CaseIterable {
  /// Download it now; it counts against its sender's daily cap.
  case download = "DOWNLOAD"

  /// Not on this network: the next network decides again.
  case wait = "WAIT"

  /// It waits for a tap: never automatic here, or its sender's cap for the day is spent.
  case tap = "TAP"
}

/// The automatic downloads' policy (`docs/protocols/attachments.md`, "On the device"): the port of
/// nyx-android's `data/attachments/transfer/AutoDownloadPolicy.kt`. The rule of each item is its
/// cell of the auto-download settings (`AutoDownloadSettingsRepository`, with the defaults of
/// `AutoDownloadSettings.defaults`), never in a whistle thread, and never for a direct image over
/// 10 MiB, measured on `padded_size`, which bounds what the download moves; a sender's `size` is
/// only a claim about the content.
///
/// On top of the rules, at most `dailyCapPerSender` items a day from one sender DID download on
/// their own, so a hostile contact cannot spend this device's grants
/// with descriptors that fetch themselves. The counts are kept on the device per UTC day
/// (`AutoDownloadCounts`), so a new process on the same day goes on from them. Only what the
/// policy lets download counts.
public final class AutoDownloadPolicy: Sendable {
  /// Automatic downloads a day from one sender DID.
  public static let dailyCapPerSender = 50

  private let settings: any AutoDownloadSettingsRepository
  private let counts: AutoDownloadCounts

  public init(settings: any AutoDownloadSettingsRepository, counts: AutoDownloadCounts) {
    self.settings = settings
    self.counts = counts
  }

  /// The rule for an item of `kind` whose `padded_size` is `paddedSize`, in a `conversation`.
  public func rule(_ conversation: ConversationType, _ kind: AttachmentKind, _ paddedSize: Int64)
    async throws -> AutoDownloadRule
  {
    if conversation == .direct && kind == .image
      && paddedSize > AutoDownloadSettings.directImageMaxBytes
    {
      return .never
    }
    return try await settings.settings().rule(type: conversation, kind: kind)
  }

  /// Whether an item of `kind` and `paddedSize` from `senderDid`, in a `conversation`, downloads on
  /// `network` now. A `AutoDownloadDecision.download` is counted against `senderDid`'s cap for the
  /// day.
  public func decide(
    _ conversation: ConversationType, _ kind: AttachmentKind, _ paddedSize: Int64,
    _ network: DownloadNetwork, _ senderDid: String
  ) async throws -> AutoDownloadDecision {
    let rule = try await rule(conversation, kind, paddedSize)
    if rule == .never { return .tap }
    if !Self.allows(rule, network) { return .wait }
    return try await counts.take(senderDid, cap: Self.dailyCapPerSender) ? .download : .tap
  }

  /// Whether `rule` lets an item move on `network`; it counts nothing.
  public static func allows(_ rule: AutoDownloadRule, _ network: DownloadNetwork) -> Bool {
    switch rule {
    case .always: network != .none
    case .unmeteredOnly: network == .unmetered
    case .never: false
    }
  }
}
