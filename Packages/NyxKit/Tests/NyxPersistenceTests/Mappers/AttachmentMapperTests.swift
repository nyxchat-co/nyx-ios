import Foundation
import NyxDomain
import NyxProtocol
import Testing

@testable import NyxPersistence

/// nyx-android's `AttachmentMapperTest`, one test for each of its tests under its name: an
/// `attachments` row as the domain sees it. The enum columns are read leniently
/// (`docs/protocols/attachments.md`, "On the device"): a value this build does not know maps to a
/// fixed fallback instead of throwing, so one odd row never takes a whole chat down with it. The
/// waveform of a voice note comes along as levels, and the sniffed type is held against the claim
/// by the sniffer's own rule.
@Suite
struct AttachmentMapperTests {
  private func summary(
    id: String = "att-0",
    itemIndex: Int = 0,
    kind: String = "IMAGE",
    mediaType: String? = nil,
    sniffedType: String?? = .none,
    filename: String? = "photo.jpg",
    width: Int? = 640,
    height: Int? = 480,
    durationMs: Int64? = nil,
    transferState: String = "AVAILABLE",
    transferredBytes: Int64 = 0,
    peerFetchState: String? = nil,
    waveform: Data? = nil
  ) -> AttachmentSummary {
    // Kotlin's defaults: the media type follows the kind, and the sniffed type the media type
    let mediaType = mediaType ?? (kind == "VIDEO" ? "video/mp4" : "image/jpeg")
    return AttachmentSummary(
      id: id, messageId: "message-1", itemIndex: itemIndex, kind: kind, mediaType: mediaType,
      sniffedType: sniffedType ?? mediaType, filename: filename,
      size: kind == "VIDEO" ? 5_000_000 : 1_000, width: width, height: height,
      durationMs: durationMs, transferState: transferState, transferredBytes: transferredBytes,
      peerFetchState: peerFetchState, preview: waveform.map { AttachmentWaveform(waveform: $0) })
  }

  @Test("should map every column of a row")
  func shouldMapEveryColumnOfARow() {
    let attachment = AttachmentMapper.toDomainModel(
      summary(
        kind: "VIDEO", filename: nil, width: 1_280, height: 720, durationMs: 12_345,
        transferState: "DOWNLOADING", transferredBytes: 65_552, peerFetchState: "FETCHED"))

    #expect(
      attachment
        == NyxDomain.Attachment(
          id: "att-0", index: 0, kind: .video, mediaType: "video/mp4", sniffedType: "video/mp4",
          filename: nil, size: 5_000_000, width: 1_280, height: 720, durationMs: 12_345,
          transferState: .downloading, transferredBytes: 65_552, peerFetchState: .fetched,
          waveform: nil, matchesClaim: true))
  }

  @Test("should read every kind, transfer state and peer fetch state this build writes")
  func shouldReadEveryKindTransferStateAndPeerFetchStateThisBuildWrites() {
    for kind in AttachmentKind.allCases {
      #expect(AttachmentMapper.toDomainModel(summary(kind: kind.rawValue)).kind == kind)
    }
    for state in TransferState.allCases {
      #expect(
        AttachmentMapper.toDomainModel(summary(transferState: state.rawValue)).transferState
          == state)
    }
    for state in PeerFetchState.allCases {
      #expect(
        AttachmentMapper.toDomainModel(summary(peerFetchState: state.rawValue)).peerFetchState
          == state)
    }
  }

  @Test("should read an unknown kind as a file")
  func shouldReadAnUnknownKindAsAFile() {
    #expect(AttachmentMapper.toDomainModel(summary(kind: "STICKER")).kind == .file)
  }

  @Test("should read an unknown transfer state as failed")
  func shouldReadAnUnknownTransferStateAsFailed() {
    #expect(
      AttachmentMapper.toDomainModel(summary(transferState: "QUEUED")).transferState == .failed)
  }

  @Test("should read an unknown peer fetch state as none, and a missing one as not tracked")
  func shouldReadAnUnknownPeerFetchStateAsNoneAndAMissingOneAsNotTracked() {
    #expect(
      AttachmentMapper.toDomainModel(summary(peerFetchState: "PURGED")).peerFetchState
        == PeerFetchState.none)
    #expect(AttachmentMapper.toDomainModel(summary(peerFetchState: nil)).peerFetchState == nil)
  }

  @Test(
    "should carry a voice note's waveform as levels from 0 to 255, and none for an item without one"
  )
  func shouldCarryAVoiceNotesWaveformAsLevelsFrom0To255() {
    let voice = AttachmentMapper.toDomainModel(
      summary(kind: "VOICE", mediaType: "audio/mp4", waveform: Data([0, 127, 255, 128])))
    #expect(voice.waveform == [0, 127, 255, 128])
    // No preview row
    #expect(
      AttachmentMapper.toDomainModel(summary(kind: "VOICE", mediaType: "audio/mp4")).waveform
        == nil)
    // A preview row with a thumbnail only
    var thumbnailOnly = summary(kind: "IMAGE")
    thumbnailOnly.preview = AttachmentWaveform(waveform: nil)
    #expect(AttachmentMapper.toDomainModel(thumbnailOnly).waveform == nil)
  }

  @Test(
    """
    should hold the sniffed type against the claim by the sniffer's rule, and nothing when \
    nothing was recognised
    """)
  func shouldHoldTheSniffedTypeAgainstTheClaimByTheSniffersRule() {
    func matches(_ kind: String, _ mediaType: String, _ sniffedType: String?) -> Bool? {
      AttachmentMapper.toDomainModel(
        summary(kind: kind, mediaType: mediaType, sniffedType: .some(sniffedType))
      ).matchesClaim
    }

    #expect(matches("FILE", "application/pdf", "text/html") == false)
    #expect(matches("FILE", "application/pdf", "application/pdf") == true)
    // An MP4 brand confirms audio/mp4 too
    #expect(matches("VOICE", "audio/mp4", "video/mp4") == true)
    // Nothing recognised confirms nothing and denies nothing
    #expect(matches("FILE", "audio/mpeg", "application/octet-stream") == nil)
    // Not sniffed yet
    #expect(matches("FILE", "application/pdf", nil) == nil)
    // A type this build does not know
    #expect(matches("FILE", "application/pdf", "application/x-nyx-future") == nil)
  }

  @Test("should put a message's attachments in item order")
  func shouldPutAMessagesAttachmentsInItemOrder() {
    let attachments = AttachmentMapper.toDomainModels([
      summary(id: "att-2", itemIndex: 2),
      summary(id: "att-0", itemIndex: 0),
      summary(id: "att-1", itemIndex: 1),
    ])

    #expect(attachments.map(\.id) == ["att-0", "att-1", "att-2"])
    #expect(attachments.map(\.index) == [0, 1, 2])
  }

  // MARK: - Beyond AttachmentMapperTest

  @Test("items with the same index keep the order they came in, as Kotlin's sortedBy keeps it")
  func sortIsStable() {
    let attachments = AttachmentMapper.toDomainModels([
      summary(id: "b", itemIndex: 1), summary(id: "a", itemIndex: 1),
      summary(id: "c", itemIndex: 0), summary(id: "d", itemIndex: 1),
    ])

    #expect(attachments.map(\.id) == ["c", "b", "a", "d"])
  }

  @Test("the enum names compare code unit for code unit, and in upper case only")
  func enumNamesAreExact() {
    #expect(AttachmentMapper.toDomainModel(summary(kind: "video")).kind == .file)
    #expect(
      AttachmentMapper.toDomainModel(summary(transferState: "available")).transferState
        == .failed)
    #expect(
      AttachmentMapper.toDomainModel(summary(peerFetchState: "")).peerFetchState
        == PeerFetchState.none)
    #expect(
      AttachmentMapper.toDomainModel(summary(sniffedType: .some("IMAGE/JPEG"))).matchesClaim
        == nil)
  }

  @Test("an empty waveform reads as no levels")
  func emptyWaveform() {
    #expect(AttachmentMapper.toDomainModel(summary(waveform: Data())).waveform == [])
  }
}
