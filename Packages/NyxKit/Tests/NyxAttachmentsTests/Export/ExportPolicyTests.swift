import NyxBlobCrypto
import NyxDomain
import NyxProtocol
import Testing

@testable import NyxAttachments

/// `ExportPolicy`, row by row of the `docs/protocols/attachments.md`, "On the device" table, for
/// direct, group and whistle conversations: what "Save to device", "Open with" and "Share" are
/// offered for, the confirmation a file asks for, the refusal of bytes that differ from their
/// claim, and every type that never goes to another app. The port of nyx-android's
/// `ExportPolicyTest`, case for case.
@Suite("ExportPolicy")
struct ExportPolicyTests {
  private static let peerConversations: [ConversationType] = [.direct, .group]
  private static let all: Set<ExportAction> = [.save, .openWith, .share]
  private static let saveOnly = ExportOptions(actions: [.save], warning: .none)
  private static let docx =
    "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
  private static let xlsx = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
  private static let pptx =
    "application/vnd.openxmlformats-officedocument.presentationml.presentation"

  private func decide(
    _ kind: AttachmentKind,
    _ claimed: String,
    _ sniffed: SniffedType?,
    filename: String? = nil,
    conversation: ConversationType = .direct,
    state: TransferState = .available,
    viewOnce: Bool = false
  ) -> ExportOptions {
    ExportPolicy.decide(
      kind: kind, claimedType: claimed, sniffedType: sniffed, filename: filename,
      conversation: conversation, state: state, viewOnce: viewOnce)
  }

  // MARK: - Direct and group

  @Test(
    "should offer save and share, with no confirmation, for images and voice in direct and group conversations"
  )
  func media() {
    let media: [(AttachmentKind, String, SniffedType)] = [
      (.image, "image/jpeg", .jpeg),
      (.image, "image/png", .png),
      (.voice, "audio/mp4", .m4a),
      (.voice, "audio/mp4", .mp4),
    ]
    for conversation in Self.peerConversations {
      for (kind, claimed, sniffed) in media {
        #expect(
          decide(kind, claimed, sniffed, conversation: conversation)
            == ExportOptions(actions: [.save, .share], warning: .none),
          "\(conversation) \(kind) \(claimed) \(sniffed)")
      }
    }
  }

  @Test(
    "should offer save, open with and share, with no confirmation, for a video that fits, in the system player"
  )
  func video() {
    for conversation in Self.peerConversations {
      #expect(
        decide(.video, "video/mp4", .mp4, conversation: conversation)
          == ExportOptions(actions: Self.all, warning: .none),
        "\(conversation)")
    }
  }

  @Test("should offer only save for a video whose bytes are not the MP4 it claims")
  func videoThatDoesNotFit() {
    #expect(decide(.video, "video/mp4", .jpeg) == Self.saveOnly)
    #expect(decide(.video, "video/mp4", nil) == Self.saveOnly)
    #expect(decide(.video, "video/quicktime", .mp4) == Self.saveOnly)
  }

  @Test(
    "should offer save, open with and share for a PDF or plain text, with the other-app confirmation"
  )
  func pdfOrText() {
    for conversation in Self.peerConversations {
      for (claimed, sniffed) in [("application/pdf", SniffedType.pdf), ("text/plain", .text)] {
        #expect(
          decide(.file, claimed, sniffed, filename: "notes", conversation: conversation)
            == ExportOptions(actions: Self.all, warning: .otherApp),
          "\(conversation) \(claimed)")
      }
    }
  }

  @Test(
    "should offer save, open with and share for OOXML and ODF documents, with the office line added"
  )
  func officeDocuments() {
    let documents: [(String, SniffedType)] = [
      (Self.docx, .docx),
      (Self.docx, .ooxml),
      (Self.xlsx, .xlsx),
      (Self.xlsx, .ooxml),
      (Self.pptx, .pptx),
      (Self.pptx, .ooxml),
      ("application/vnd.oasis.opendocument.text", .odt),
      ("application/vnd.oasis.opendocument.spreadsheet", .ods),
      ("application/vnd.oasis.opendocument.presentation", .odp),
      ("application/vnd.oasis.opendocument.graphics", .odg),
    ]
    for conversation in Self.peerConversations {
      for (claimed, sniffed) in documents {
        #expect(
          decide(
            .file, claimed, sniffed, filename: "Quarterly report.docx", conversation: conversation)
            == ExportOptions(actions: Self.all, warning: .officeDocument),
          "\(conversation) \(claimed) \(sniffed)")
      }
    }
  }

  @Test("should offer only save for a file whose type is not on the open-with list")
  func saveOnlyTypes() {
    let files: [(String, SniffedType)] = [
      ("image/jpeg", .jpeg),
      ("image/gif", .gif),
      ("video/quicktime", .quicktime),
      ("application/octet-stream", .unknown),
      ("application/vnd.ms-word.document.macroEnabled.12", .docx),
      ("application/vnd.openxmlformats-officedocument.wordprocessingml.template", .docx),
    ]
    for conversation in Self.peerConversations {
      for (claimed, sniffed) in files {
        #expect(
          decide(.file, claimed, sniffed, conversation: conversation) == Self.saveOnly,
          "\(conversation) \(claimed)")
      }
    }
  }

  // MARK: - Whistle

  @Test("should offer nothing at all in a whistle thread")
  func whistle() {
    let items: [(AttachmentKind, String, SniffedType)] = [
      (.image, "image/jpeg", .jpeg),
      (.video, "video/mp4", .mp4),
      (.voice, "audio/mp4", .m4a),
      (.file, "application/pdf", .pdf),
      (.file, "text/plain", .text),
      (.file, Self.docx, .docx),
      (.file, "application/zip", .zip),
    ]
    for (kind, claimed, sniffed) in items {
      #expect(
        decide(kind, claimed, sniffed, conversation: .whistle) == .none, "\(kind) \(claimed)")
    }
  }

  @Test(
    "should offer nothing for an organisation image, downloaded at its one padded size, nor for a file the source sent"
  )
  func organisationImageAndSourceFile() {
    // An organisation's image: a JPEG of padded_size 2 097 152, verified on this device.
    // The policy reads no size: the thread alone refuses it, whatever the item is.
    #expect(
      decide(.image, "image/jpeg", .jpeg, conversation: .whistle, state: .available) == .none)
    // A file the source sent there: whatever the state it is in
    for state in [TransferState.preparing, .encrypted, .uploading, .uploaded, .failed] {
      #expect(
        decide(
          .file, "application/pdf", .pdf, filename: "document.pdf", conversation: .whistle,
          state: state) == .none,
        "\(state)")
    }
  }

  // MARK: - View once

  @Test("should offer nothing for an item of a view-once message, whatever it is")
  func viewOnce() {
    let items: [(AttachmentKind, String, SniffedType)] = [
      (.image, "image/jpeg", .jpeg),
      (.image, "image/png", .png),
      (.video, "video/mp4", .mp4),
      (.voice, "audio/mp4", .m4a),
      (.file, "application/pdf", .pdf),
    ]
    for conversation in Self.peerConversations {
      for (kind, claimed, sniffed) in items {
        #expect(
          decide(kind, claimed, sniffed, conversation: conversation, viewOnce: true) == .none,
          "\(conversation) \(kind) \(claimed)")
        #expect(
          decide(kind, claimed, nil, conversation: conversation, viewOnce: true) == .none,
          "\(conversation) \(kind) \(claimed) unsniffed")
      }
    }
  }

  // MARK: - The item's state

  @Test("should offer nothing for an item that is not here whole on this device")
  func notAvailable() {
    for state in TransferState.allCases where !ExportPolicy.exportableStates.contains(state) {
      for conversation in Self.peerConversations {
        #expect(
          decide(.file, "application/pdf", .pdf, conversation: conversation, state: state)
            == .none,
          "\(conversation) \(state)")
        #expect(
          decide(.image, "image/jpeg", .jpeg, conversation: conversation, state: state) == .none,
          "\(conversation) \(state)")
      }
    }
  }

  @Test("should offer an item this device sent from its encryption on what a received one gets")
  func sentItems() {
    #expect(ExportPolicy.exportableStates == [.available, .encrypted, .uploading, .uploaded])
    for state in [TransferState.encrypted, .uploading, .uploaded] {
      for conversation in Self.peerConversations {
        #expect(
          decide(.image, "image/jpeg", .jpeg, conversation: conversation, state: state)
            == decide(.image, "image/jpeg", .jpeg, conversation: conversation),
          "\(conversation) \(state)")
        #expect(
          decide(.video, "video/mp4", .mp4, conversation: conversation, state: state)
            == ExportOptions(actions: Self.all, warning: .none),
          "\(conversation) \(state)")
        #expect(
          decide(.file, "application/pdf", .pdf, conversation: conversation, state: state)
            == ExportOptions(actions: Self.all, warning: .otherApp),
          "\(state)")
        // Save is always among them
        #expect(
          decide(.voice, "audio/mp4", .m4a, conversation: conversation, state: state).actions
            .contains(.save),
          "\(state)")
      }
    }
  }

  @Test("should offer a failed send nothing, as the file of one that did not leave is not offered")
  func failedSend() {
    #expect(decide(.image, "image/jpeg", .jpeg, state: .failed) == .none)
  }

  // MARK: - Bytes against the claim

  @Test("should hand nothing to another app whose sniffed type differs from the claimed one")
  func mismatches() {
    let mismatches: [(AttachmentKind, String, SniffedType)] = [
      (.file, "application/pdf", .text),
      (.file, "application/pdf", .unknown),
      (.file, "application/pdf", .zip),
      (.file, "text/plain", .html),
      (.file, "text/plain", .svg),
      (.file, "text/plain", .unknown),
      (.file, Self.docx, .xlsx),
      (.file, Self.docx, .apk),
      (.file, Self.docx, .jar),
      (.file, Self.docx, .zip),
      (.file, "application/vnd.oasis.opendocument.text", .ods),
      (.file, "application/vnd.oasis.opendocument.text", .epub),
      (.image, "image/jpeg", .png),
      (.image, "image/jpeg", .webp),
      (.image, "image/png", .svg),
      (.video, "video/mp4", .quicktime),
      (.video, "video/mp4", .html),
      (.voice, "audio/mp4", .unknown),
    ]
    for conversation in Self.peerConversations {
      for (kind, claimed, sniffed) in mismatches {
        #expect(
          decide(kind, claimed, sniffed, conversation: conversation) == Self.saveOnly,
          "\(conversation) \(kind) \(claimed) \(sniffed)")
      }
    }
  }

  @Test("should hand nothing to another app before the bytes were sniffed")
  func notSniffed() {
    for conversation in Self.peerConversations {
      #expect(decide(.file, "application/pdf", nil, conversation: conversation) == Self.saveOnly)
      #expect(decide(.image, "image/jpeg", nil, conversation: conversation) == Self.saveOnly)
    }
  }

  // MARK: - What never goes to another app

  @Test(
    "should never open or share an app, markup, script, contact card, calendar or archive, even when the bytes agree"
  )
  func forbiddenTypes() {
    let forbidden: [(String, SniffedType)] = [
      ("application/vnd.android.package-archive", .apk),
      ("text/html", .html),
      ("application/xhtml+xml", .xml),
      ("image/svg+xml", .svg),
      ("application/xml", .xml),
      ("text/xml", .xml),
      ("text/javascript", .text),
      ("application/javascript", .text),
      ("text/vcard", .text),
      ("text/x-vcard", .text),
      ("text/calendar", .text),
      ("application/zip", .zip),
      ("application/java-archive", .jar),
      ("application/epub+zip", .epub),
      ("application/x-7z-compressed", .unknown),
      ("application/vnd.rar", .unknown),
      ("application/gzip", .unknown),
      ("application/x-tar", .unknown),
    ]
    for conversation in Self.peerConversations {
      for (claimed, sniffed) in forbidden {
        #expect(
          decide(.file, claimed, sniffed, conversation: conversation) == Self.saveOnly,
          "\(conversation) \(claimed)")
      }
    }
  }

  @Test(
    "should never open or share a file named as an app, markup, script, contact card, calendar or archive"
  )
  func forbiddenNames() {
    let names = [
      "invoice.pdf.apk", "page.html", "page.HTM", "page.xhtml", "logo.svg", "feed.xml", "run.js",
      "run.mjs", "contact.vcf", "meeting.ics", "bundle.zip", "lib.jar", "photos.7z", "photos.rar",
      "backup.tar.gz", "book.epub",
    ]
    for conversation in Self.peerConversations {
      for name in names {
        #expect(
          decide(.file, "application/pdf", .pdf, filename: name, conversation: conversation)
            == Self.saveOnly,
          "\(conversation) \(name)")
      }
    }
  }

  @Test("should offer open with for a file whose name has no extension or one on the list")
  func allowedNames() {
    for name in [nil, "notes", "Notes.PDF", "report.final.pdf", ".hidden", "trailing."] {
      #expect(
        decide(.file, "application/pdf", .pdf, filename: name)
          == ExportOptions(actions: Self.all, warning: .otherApp),
        "\(name ?? "nil")")
    }
  }
}
