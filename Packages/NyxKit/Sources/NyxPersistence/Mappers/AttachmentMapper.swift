import NyxBlobCrypto
import NyxDomain
import NyxProtocol

/// Maps `attachments` rows to the domain's `Attachment`: nyx-android's `AttachmentMapper`
/// (`data/local/database/mapper/AttachmentMapper.kt`).
///
/// The enum columns are read leniently (`docs/protocols/attachments.md`, "On the device"): a name
/// this build does not know falls back instead of throwing, so one odd row never fails the whole
/// message list. An unknown kind reads as `file`, the kind shown without decoding anything; an
/// unknown transfer state as `failed`, which starts no transfer and is never `available`; an
/// unknown peer fetch state as `none`.
///
/// The sniffed type is held against the claimed one here, by the sniffer's own rule
/// (`MediaSniffer.matchesClaim(_:sniffed:)`), so the bubble says what the bytes are without
/// knowing the rule.
public enum AttachmentMapper {
  /// The item `summary` describes.
  public static func toDomainModel(_ summary: AttachmentSummary) -> Attachment {
    Attachment(
      id: summary.id,
      index: summary.itemIndex,
      kind: KotlinEnumName.value(summary.kind, of: AttachmentKind.self) ?? .file,
      mediaType: summary.mediaType,
      sniffedType: summary.sniffedType,
      filename: summary.filename,
      size: summary.size,
      width: summary.width,
      height: summary.height,
      durationMs: summary.durationMs,
      transferState: KotlinEnumName.value(summary.transferState, of: TransferState.self)
        ?? .failed,
      transferredBytes: summary.transferredBytes,
      peerFetchState: summary.peerFetchState.map {
        KotlinEnumName.value($0, of: PeerFetchState.self) ?? PeerFetchState.none
      },
      waveform: summary.preview?.waveform.map { bytes in bytes.map { Int($0) } },
      matchesClaim: matchesClaim(summary.mediaType, summary.sniffedType))
  }

  /// The items of a message in item order, whatever order the rows came in; rows with the same
  /// index keep their order, as Kotlin's stable `sortedBy` keeps it.
  public static func toDomainModels(_ summaries: [AttachmentSummary]) -> [Attachment] {
    summaries.enumerated()
      .sorted { ($0.element.itemIndex, $0.offset) < ($1.element.itemIndex, $1.offset) }
      .map { toDomainModel($0.element) }
  }

  /// Whether bytes sniffed as `sniffedType` are what `mediaType` claims: nil while nothing was
  /// sniffed, and when the sniffer recognised nothing (`SniffedType.unknown`) or named a type this
  /// build does not know, since neither says anything of the claim.
  private static func matchesClaim(_ mediaType: String, _ sniffedType: String?) -> Bool? {
    guard let sniffedType,
      let sniffed = SniffedType.allCases.first(where: {
        $0.mediaType.utf8.elementsEqual(sniffedType.utf8)
      }),
      sniffed != .unknown
    else { return nil }
    return MediaSniffer.matchesClaim(mediaType, sniffed: sniffed)
  }
}
