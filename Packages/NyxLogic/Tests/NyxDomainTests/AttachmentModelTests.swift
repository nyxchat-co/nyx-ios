import NyxFoundation
import NyxProtocol
import Testing

@testable import NyxDomain

/// The attachment models' own rules: the refusal a whistle send throws, the auto-download
/// defaults, and the descriptions that keep sources, names and URIs out of
/// logs.
struct AttachmentModelTests {
  // MARK: AttachmentRefusal

  @Test("should throw each refusal as a validation error whose field names it, and read it back")
  func refusalRoundTrip() {
    for refusal in AttachmentRefusal.allCases {
      let error = refusal.error()

      guard case .validationError(let message, let messageKey, let field, let cause) = error else {
        Issue.record("\(refusal.rawValue) is not a validation error")
        continue
      }
      #expect(message == "Whistle refuses this attachment: \(refusal.rawValue)")
      #expect(messageKey == nil)
      #expect(field == refusal.field)
      #expect(cause == nil)
      #expect(AttachmentRefusal.of(error) == refusal)
    }
  }

  @Test("should name the fields of the refusals as Android does")
  func refusalFields() {
    #expect(
      AttachmentRefusal.allCases.map(\.field) == [
        "whistle_attachments", "whistle_attachment_kind", "whistle_attachment_size",
        "whistle_photo_as_file",
      ])
  }

  @Test("should read no refusal from another error, or from a validation error of another field")
  func noRefusal() {
    #expect(AttachmentRefusal.of(.validationError(field: "display_name")) == nil)
    #expect(AttachmentRefusal.of(.validationError()) == nil)
    #expect(AttachmentRefusal.of(.generalError()) == nil)
    #expect(AttachmentRefusal.of(.messageError(message: "whistle_attachments")) == nil)
  }

  // MARK: AutoDownloadSettings

  @Test("should default to the documented table")
  func defaults() {
    let settings = AutoDownloadSettings.defaults

    #expect(settings.rule(type: .direct, kind: .voice) == .always)
    #expect(settings.rule(type: .direct, kind: .image) == .always)
    #expect(settings.rule(type: .direct, kind: .video) == .never)
    #expect(settings.rule(type: .direct, kind: .file) == .never)
    #expect(settings.rule(type: .group, kind: .voice) == .always)
    #expect(settings.rule(type: .group, kind: .image) == .unmeteredOnly)
    #expect(settings.rule(type: .group, kind: .video) == .never)
    #expect(settings.rule(type: .group, kind: .file) == .never)
    #expect(settings.direct.count == 4)
    #expect(settings.group.count == 4)
    #expect(AutoDownloadSettings.directImageMaxBytes == 10_485_760)
  }

  @Test("should take a cell's default when the settings name none, and never in a whistle thread")
  func ruleFallback() {
    let settings = AutoDownloadSettings(direct: [.video: .always], group: [:])

    #expect(settings.rule(type: .direct, kind: .video) == .always)
    #expect(settings.rule(type: .direct, kind: .image) == .always)
    #expect(settings.rule(type: .group, kind: .image) == .unmeteredOnly)
    for kind in AttachmentKind.allCases {
      #expect(
        AutoDownloadSettings(direct: [kind: .always], group: [kind: .always]).rule(
          type: .whistle, kind: kind) == .never)
    }
  }

  // MARK: TransferState

  @Test("should keep the Kotlin names as raw values, as nyx-android stores them")
  func rawValues() {
    #expect(TransferState.expiredBeforeSending.rawValue == "EXPIRED_BEFORE_SENDING")
  }

  // MARK: Descriptions

  @Test("should leave the source URI out of an outgoing item's description")
  func outgoingDescription() {
    let item = OutgoingAttachment(sourceUri: "file:///private/photo.jpg", kind: .image)

    #expect(
      "\(item)" == "OutgoingAttachment(kind=IMAGE, sentAsFile=false, keepOriginalName=false)")
    #expect(String(reflecting: item) == "\(item)")
    #expect(
      "\(OutgoingAttachment(sourceUri: "x", kind: .file, sentAsFile: true, keepOriginalName: true))"
        == "OutgoingAttachment(kind=FILE, sentAsFile=true, keepOriginalName=true)")
  }

  @Test("should leave the name out of a picked source's description")
  func pickedSourceDescription() {
    #expect(
      "\(PickedSource(kind: .stillImage, size: 1_234, displayName: "secret.jpg"))"
        == "PickedSource(kind=STILL_IMAGE, size=1234)")
    #expect("\(PickedSource(kind: .other, size: nil))" == "PickedSource(kind=OTHER, size=null)")
    #expect(
      String(reflecting: PickedSource(kind: .video, size: 1, displayName: "a"))
        == "PickedSource(kind=VIDEO, size=1)")
  }

  @Test("should describe a camera target, a save and a hand-off by their type or action only")
  func pathFreeDescriptions() {
    let target = CameraVideoTarget(sourceUri: "nyx-camera://1", filePath: "/tmp/video.mp4")
    let save = SaveDocument(fileName: "report.pdf", mediaType: "application/pdf")
    let ticket = ExportHandoff(
      action: .openWith, contentUri: "file:///export/abc", mediaType: "application/pdf",
      displayName: "report.pdf")

    #expect("\(target)" == "CameraVideoTarget")
    #expect(String(reflecting: target) == "CameraVideoTarget")
    #expect("\(save)" == "SaveDocument")
    #expect(String(reflecting: save) == "SaveDocument")
    #expect("\(ticket)" == "ExportHandoff(action=OPEN_WITH)")
    #expect(String(reflecting: ticket) == "ExportHandoff(action=OPEN_WITH)")
  }

  @Test("should describe an export request as Kotlin does, without the document URI of a save")
  func exportRequestDescriptions() {
    let ticket = ExportHandoff(
      action: .share, contentUri: "file:///export/abc", mediaType: "image/jpeg", displayName: "a")

    #expect(
      "\(ExportAttachmentRequest.options(attachmentId: "a-1"))" == "Options(attachmentId=a-1)")
    #expect(
      "\(ExportAttachmentRequest.deliver(attachmentId: "a-1", action: .share))"
        == "Deliver(attachmentId=a-1, action=SHARE)")
    #expect(
      "\(ExportAttachmentRequest.save(attachmentId: "a-1", documentUri: "content://secret"))"
        == "Save(attachmentId=a-1)")
    #expect(
      "\(ExportAttachmentRequest.finished(ticket: ticket))"
        == "Finished(ticket=ExportHandoff(action=SHARE))")
    #expect(
      String(reflecting: ExportAttachmentRequest.save(attachmentId: "a-1", documentUri: "x"))
        == "Save(attachmentId=a-1)")
  }

  @Test("should describe a recording result by its case, and its draft by the draft's description")
  func voiceRecordingDescription() {
    let draft = FakeDraft()

    #expect("\(VoiceRecordingResult.recorded(draft: draft))" == "Recorded(FakeDraft)")
    #expect("\(VoiceRecordingResult.failed(reason: .tooShort))" == "Failed(reason=TOO_SHORT)")
    #expect(VoiceRecordingLimits.minDurationMs == 1_000)
    #expect(VoiceRecordingLimits.maxDurationMs == 1_800_000)
  }

  @Test("should describe a view error by its reason only")
  func viewErrorDescription() {
    for reason in AttachmentViewError.Reason.allCases {
      #expect("\(AttachmentViewError(reason))" == reason.rawValue)
      #expect(String(reflecting: AttachmentViewError(reason)) == reason.rawValue)
    }
  }

  @Test("should name an item or its preview by the item's local id")
  func imageRef() {
    #expect(AttachmentImageRef.item("a-1") == AttachmentImageRef(attachmentId: "a-1", part: .item))
    #expect(
      AttachmentImageRef.preview("a-1") == AttachmentImageRef(attachmentId: "a-1", part: .preview))
    #expect(AttachmentImageRef.item("a-1") != AttachmentImageRef.preview("a-1"))
  }
}

private final class FakeDraft: VoiceNoteDraft, CustomStringConvertible {
  let durationMs: Int64 = 1_000
  let waveform: [UInt8] = [0]
  let paddedSize: Int64 = 4_096
  let playbackId = "draft-fake"
  func discard() {}
  var description: String { "FakeDraft" }
}
