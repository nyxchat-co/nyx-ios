import NyxBlobCrypto
import NyxDomain
import NyxProtocol

/// What a received item may do outside the app (`docs/protocols/attachments.md`, "On the device"),
/// from its row and its sniffed bytes alone. Pure: it reads nothing.
///
/// | | Direct and group | Whistle |
/// |---|---|---|
/// | Save to device | every kind | no |
/// | Open with | video, and files on the open-with list | no |
/// | Share | images, video and voice notes, and files on the open-with list | no |
///
/// - **Never a view-once item**: it opens once, from its bubble, and nothing of it leaves the app.
/// - **Items that are here whole** (`exportableStates`): a received object verified on this device
///   (`AVAILABLE`), and an item this device sent from its encryption on (`ENCRYPTED`, `UPLOADING`,
///   `UPLOADED`), whose file holds the whole object under its key, so a file we sent can be saved
///   again like one we received. Nothing else is offered.
/// - **The open-with list** is of claimed types: `application/pdf`, `text/plain`, and the OOXML and
///   ODF document types. A file goes to another app only when its claimed type is on it, its
///   sniffed type agrees with that claim (`MediaSniffer.matchesClaim`), and its name does not end
///   in the extension of a type that never goes (`forbiddenExtensions`). The sniffer tells ZIP
///   containers apart by entry names the sender chose, so the list of claimed types is what keeps
///   apps, archives and markup away from other apps; the hand-off carries the claimed type, never
///   the sniffed one. A save stays on the device and is named and typed by the bytes instead
///   (`SavedDocuments`).
/// - **Never to another app**: APK, HTML, XHTML, SVG, XML, JavaScript, vCard, iCalendar and
///   archives, by type and by name. None of their types is on the list.
/// - **Images, video and voice** go only as what they claim and their bytes fit
///   (`MediaSniffer.fitsKind`): a JPEG or PNG, an MP4. One that does not fit shows as a file
///  , and as a file of an image or video type it is not on the list: save only. A video
///   that fits also opens in the device's player (`ExportAction.openWith`); a picture or a voice
///   note is only shared, since the app shows and plays those itself.
/// - **The confirmation**: a file that may go to another app asks first (`ExportWarning.otherApp`),
///   and an OOXML or ODF document adds the office line (`ExportWarning.officeDocument`). Images,
///   video and voice notes ask nothing: re-encoded or sniffed media cannot fetch anything, and
///   what this device sent was prepared by it.
///
/// Types and extensions compare by their UTF-16 code units, as Kotlin's do.
enum ExportPolicy {
  private static let pdf = "application/pdf"
  private static let text = "text/plain"

  /// The states whose file holds the whole object: a received item once verified, and one this
  /// device sent from its encryption on.
  static let exportableStates: Set<TransferState> = [.available, .encrypted, .uploading, .uploaded]

  /// The OOXML and ODF document types: the open-with list's documents, which add the office line.
  private static let officeDocumentTypes: Set<CodeUnitKey> = Set(
    [SniffedType.docx, .xlsx, .pptx, .odt, .ods, .odp, .odg].map { CodeUnitKey($0.mediaType) })

  /// The claimed types a file may be opened with in another app, and shared as.
  private static let openWithTypes: Set<CodeUnitKey> = officeDocumentTypes.union([
    CodeUnitKey(pdf), CodeUnitKey(text),
  ])

  /// The extensions of what never goes to another app, matched against the last extension of the
  /// item's name: Android apps and their bundles, Java archives and dex, HTML, XHTML, SVG, XML and
  /// XSLT, JavaScript, vCard, iCalendar, and archives. A claim on the open-with list with a name
  /// like `invoice.pdf.apk` is the sign of a file made to be two things at once. A save strips
  /// each of them from the name it suggests (`SavedDocuments`).
  static let forbiddenExtensions: [String] = [
    "apk", "apks", "apkm", "xapk", "aab", "dex", "jar",
    "html", "htm", "shtml", "xhtml", "xht", "mht", "mhtml", "svg", "svgz", "xml", "xsl", "xslt",
    "js", "mjs", "cjs", "vcf", "vcard", "ics", "ical", "ifb",
    "zip", "7z", "rar", "tar", "gz", "tgz", "bz2", "xz", "zst", "cab", "epub",
  ]

  private static let forbidden = Set(forbiddenExtensions.map(CodeUnitKey.init))

  /// What an item with these values offers.
  ///
  /// - Parameters:
  ///   - kind: the item's kind
  ///   - claimedType: the media type its descriptor claims
  ///   - sniffedType: what its decrypted first bytes are, or nil when they were not read
  ///   - filename: its sanitised name, files only
  ///   - conversation: the kind of conversation its message is in
  ///   - state: where it is in its pipeline
  ///   - viewOnce: whether its message is view once, which is offered nothing; no default, so a
  ///     caller that forgets it does not compile
  static func decide(
    kind: AttachmentKind,
    claimedType: String,
    sniffedType: SniffedType?,
    filename: String?,
    conversation: ConversationType,
    state: TransferState,
    viewOnce: Bool
  ) -> ExportOptions {
    if viewOnce || conversation == .whistle || !exportableStates.contains(state) { return .none }

    let toOtherApps: Bool
    if let sniffedType, !hasForbiddenExtension(filename) {
      switch kind {
      case .image, .video, .voice:
        toOtherApps = MediaSniffer.fitsKind(
          kind, claimedMediaType: claimedType, sniffed: sniffedType)
      case .file:
        toOtherApps =
          openWithTypes.contains(CodeUnitKey(claimedType))
          && MediaSniffer.matchesClaim(claimedType, sniffed: sniffedType)
      }
    } else {
      toOtherApps = false
    }
    if !toOtherApps { return ExportOptions(actions: [.save], warning: .none) }

    switch kind {
    case .image, .voice:
      return ExportOptions(actions: [.save, .share], warning: .none)
    case .video:
      return ExportOptions(actions: [.save, .openWith, .share], warning: .none)
    case .file:
      return ExportOptions(
        actions: [.save, .openWith, .share],
        warning: officeDocumentTypes.contains(CodeUnitKey(claimedType))
          ? .officeDocument : .otherApp)
    }
  }

  /// Whether `claimedType` could go to another app at all, before any byte is read.
  static func mayGoToOtherApps(kind: AttachmentKind, claimedType: String) -> Bool {
    switch kind {
    case .image, .video, .voice: true
    case .file: openWithTypes.contains(CodeUnitKey(claimedType))
    }
  }

  private static func hasForbiddenExtension(_ filename: String?) -> Bool {
    guard let filename, let dot = filename.unicodeScalars.lastIndex(of: ".") else { return false }
    let scalars = filename.unicodeScalars
    let fileExtension = String(String.UnicodeScalarView(scalars[scalars.index(after: dot)...]))
    return forbidden.contains(CodeUnitKey(fileExtension.lowercased()))
  }
}
