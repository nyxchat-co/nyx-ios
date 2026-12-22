import NyxProtocol

/// What the first bytes of a decrypted attachment are, whatever the descriptor claims:
/// nyx-android's `SniffedType`, in its order.
public enum SniffedType: CaseIterable, Sendable {
  case jpeg
  case png
  case gif
  case webp
  /// HEIF, HEIC included: writers lead with either brand, so the brand does not tell them apart.
  case heif
  case avif
  /// An ISO base media file with an MP4 brand. Nyx's own video and voice notes are these, and so
  /// is audio-only MP4 from writers that lead with `mp42` or `isom`.
  case mp4
  /// An MP4 whose brand says audio only (`M4A `, `M4B `).
  case m4a
  case quicktime
  case pdf
  /// A ZIP archive that none of the container types below describes.
  case zip
  /// OOXML documents: an OPC package whose parts sit under `word/`, `xl/` or `ppt/`.
  case docx
  case xlsx
  case pptx
  /// An OPC package whose head names no `word/`, `xl/` or `ppt/` part. Its media type is the
  /// prefix the three OOXML document types share, not a registered type.
  case ooxml
  /// ODF documents and EPUB books, which name their type in a stored first entry `mimetype`, in
  /// an archive with nothing of an app.
  case odt
  case ods
  case odp
  case odg
  case epub
  /// An Android app: an `AndroidManifest.xml` or `classes*.dex` entry, whatever else is there.
  case apk
  /// A Java archive: a `META-INF/` entry, nothing of an app, and no first entry `mimetype`, behind
  /// which ODF and EPUB keep their manifest in `META-INF/`.
  case jar
  case html
  case svg
  case xml
  case text
  /// Nothing recognisable. It confirms no claim.
  case unknown

  public var mediaType: String {
    switch self {
    case .jpeg: "image/jpeg"
    case .png: "image/png"
    case .gif: "image/gif"
    case .webp: "image/webp"
    case .heif: "image/heif"
    case .avif: "image/avif"
    case .mp4: "video/mp4"
    case .m4a: "audio/mp4"
    case .quicktime: "video/quicktime"
    case .pdf: "application/pdf"
    case .zip: "application/zip"
    case .docx: "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
    case .xlsx: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
    case .pptx: "application/vnd.openxmlformats-officedocument.presentationml.presentation"
    case .ooxml: "application/vnd.openxmlformats-officedocument"
    case .odt: "application/vnd.oasis.opendocument.text"
    case .ods: "application/vnd.oasis.opendocument.spreadsheet"
    case .odp: "application/vnd.oasis.opendocument.presentation"
    case .odg: "application/vnd.oasis.opendocument.graphics"
    case .epub: "application/epub+zip"
    case .apk: "application/vnd.android.package-archive"
    case .jar: "application/java-archive"
    case .html: "text/html"
    case .svg: "image/svg+xml"
    case .xml: "application/xml"
    case .text: "text/plain"
    case .unknown: "application/octet-stream"
    }
  }
}

/// Sniffs decrypted attachment bytes before anything renders them (`docs/protocols/attachments.md`,
/// "On the device"): nyx-android's `MediaSniffer`, rule for rule. Its `jpegFrame` lives in
/// NyxProtocol as `JpegFrame.read`, which the descriptor codec checks a thumbnail with;
/// `jpegFrame(_:)` here hands over to it.
///
/// The descriptor's `media_type` is only a claim. What may render inline is decided here, by
/// the bytes, against an explicit allowlist: JPEG and PNG for images, MP4 for video and voice.
/// WebP, GIF, HEIF and AVIF are never decoded from a peer, and SVG and HTML are never images,
/// even though SVG's media type starts with `image/`. An item whose bytes do not fit its kind is
/// shown as a file ("Content doesn't match its type").
///
/// A ZIP container is an app, an ODF document or an EPUB, a Java archive or an Office document by
/// the entry names in its local file headers, read without inflating anything; any other is a ZIP.
///
/// Everything here reads at most `headSize` bytes and allocates nothing in proportion to them.
public enum MediaSniffer {
  /// How many decrypted bytes the sniffer looks at.
  public static let headSize = 4_096

  private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

  private static let mp4Brands: Set<String> = [
    "isom", "iso2", "iso3", "iso4", "iso5", "iso6", "mp41", "mp42", "avc1", "M4V ", "dash",
  ]
  private static let m4aBrands: Set<String> = ["M4A ", "M4B "]
  private static let heifBrands: Set<String> = [
    "heic", "heix", "hevc", "hevx", "heim", "heis", "hevm", "hevs", "mif1", "msf1",
  ]
  private static let avifBrands: Set<String> = ["avif", "avis"]
  private static let quickTimeBrand = "qt  "

  /// Tags that make a document HTML when one opens it, after leading whitespace (the WHATWG
  /// MIME Sniffing "HTML" patterns). Each must be followed by a space or `>`.
  private static let htmlTags = [
    "<!DOCTYPE HTML", "<HTML", "<HEAD", "<SCRIPT", "<IFRAME", "<H1", "<DIV", "<FONT", "<TABLE",
    "<A", "<STYLE", "<TITLE", "<B", "<BODY", "<BR", "<P", "<!--",
  ]

  /// What `head` is, from its first bytes.
  public static func sniff(_ head: [UInt8]) -> SniffedType {
    sniff(head, length: head.count)
  }

  /// What `head` is, from its first `length` bytes.
  public static func sniff(_ head: [UInt8], length: Int) -> SniffedType {
    let size = min(length, head.count, headSize)
    guard size > 0 else { return .unknown }
    let bytes = size == head.count ? head : Array(head[0..<size])

    if let type = binaryType(bytes) { return type }

    // UTF-16 and UTF-32 text is not guessed at: nothing in Nyx needs it, and HTML hides well there.
    if bytes.starts(with: [0xFE, 0xFF]) || bytes.starts(with: [0xFF, 0xFE]) { return .unknown }

    if let type = markupType(bytes) { return type }

    return bytes.contains(where: isBinaryByte) ? .unknown : .text
  }

  /// Whether bytes sniffed as `sniffed` may be shown inline as `kind` while claiming
  /// `claimedMediaType`: an `image` only as JPEG or PNG and exactly as claimed, or as the GIF, WebP
  /// or PNG that one of the animated types names (`AnimatedImageTypes`), a `video` only
  /// as MP4, a `voice` note only as MP4 or M4A. A `file` is a file whatever it holds.
  public static func fitsKind(
    _ kind: AttachmentKind,
    claimedMediaType: String,
    sniffed: SniffedType
  ) -> Bool {
    switch kind {
    case .image:
      ((sniffed == .jpeg || sniffed == .png) && claimedMediaType == sniffed.mediaType)
        || AnimatedImageTypes.sniffedType(of: claimedMediaType) == sniffed.mediaType
    case .video:
      sniffed == .mp4 && claimedMediaType == SniffedType.mp4.mediaType
    case .voice:
      (sniffed == .mp4 || sniffed == .m4a) && claimedMediaType == SniffedType.m4a.mediaType
    case .file:
      true
    }
  }

  /// Whether the bytes are what `claimedMediaType` says. A file whose bytes differ from its claim
  /// is never handed to another app. A match is only one condition for that: the attachments
  /// protocol allowlist of claimed types is the other, and it is what keeps apps, archives and
  /// markup from other apps, because ZIP containers are told apart by entry names the sender chose.
  ///
  /// - `SniffedType.unknown` confirms nothing.
  /// - `SniffedType.ooxml` confirms any of the three OOXML document types; `.docx`, `.xlsx` and
  ///   `.pptx` confirm only their own. None of them confirms a macro-enabled or template type,
  ///   which the head cannot tell from a document.
  /// - `SniffedType.heif` confirms `image/heic` too, and `SniffedType.mp4` confirms `audio/mp4`
  ///   too, because their brands do not separate the two.
  public static func matchesClaim(_ claimedMediaType: String, sniffed: SniffedType) -> Bool {
    switch sniffed {
    case .unknown:
      false
    case .ooxml:
      ooxmlDocumentTypes.contains(claimedMediaType)
    case .heif:
      claimedMediaType == sniffed.mediaType || claimedMediaType == heicMediaType
    case .mp4:
      claimedMediaType == sniffed.mediaType || claimedMediaType == SniffedType.m4a.mediaType
    default:
      claimedMediaType == sniffed.mediaType
    }
  }

  private static let heicMediaType = "image/heic"

  private static let ooxmlDocumentTypes: Set<String> = [
    SniffedType.docx.mediaType, SniffedType.xlsx.mediaType, SniffedType.pptx.mediaType,
  ]

  /// The frame header of the JPEG in `bytes`: `JpegFrame.read` in NyxProtocol, nyx-android's
  /// `MediaSniffer.jpegFrame`.
  public static func jpegFrame(_ bytes: [UInt8]) -> JpegFrame? {
    JpegFrame.read(bytes)
  }

  private static func binaryType(_ bytes: [UInt8]) -> SniffedType? {
    if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return .jpeg }
    if bytes.starts(with: pngSignature) { return .png }
    if regionIsAscii(bytes, 0, "GIF87a") || regionIsAscii(bytes, 0, "GIF89a") { return .gif }
    if regionIsAscii(bytes, 0, "RIFF") && latin1(bytes, 8, 4) == "WEBP" { return .webp }
    if latin1(bytes, 4, 4) == "ftyp" { return isoBrandType(latin1(bytes, 8, 4)) }
    if regionIsAscii(bytes, 0, "%PDF-") { return .pdf }
    if isZipLocalHeader(bytes, 0) { return zipType(bytes) }
    if bytes.starts(with: [0x50, 0x4B, 0x05, 0x06]) { return .zip }
    return nil
  }

  // MARK: - ZIP containers

  /// The fixed part of a ZIP local file header (APPNOTE 4.3.7) and the fields read from it.
  private static let zipHeaderSize = 30
  private static let zipFlags = 6
  private static let zipMethod = 8
  private static let zipCompressedSize = 18
  private static let zipNameLength = 26
  private static let zipExtraLength = 28

  /// General-purpose bit 3: the sizes follow the data, and the header holds zeros.
  private static let zipDataDescriptor = 0x0008
  private static let zipStored = 0

  /// A size that is really in the ZIP64 extra field.
  private static let zip64Size = 0xFFFF_FFFF

  private static let mimetypeEntry = "mimetype"

  private static let mimetypeTypes: [SniffedType] = [.odt, .ods, .odp, .odg, .epub]

  /// OPC package entries (ECMA-376 Part 2) other than the document parts.
  private static let contentTypesEntry = "[Content_Types].xml"
  private static let opcFolders = ["_rels/", "docProps/", "customXml/"]

  private static let seenApp = 1
  private static let seenJava = 2
  private static let seenOpc = 4
  private static let seenWord = 8
  private static let seenSheet = 16
  private static let seenSlides = 32
  private static let seenParts = seenWord | seenSheet | seenSlides

  /// A ZIP archive by the local file headers in its head. Nothing is inflated.
  ///
  /// - An app's entries make it `SniffedType.apk`, whatever else is there.
  /// - Otherwise a first entry named `mimetype` makes it an ODF-style container: the document
  ///   that entry names when it is stored and holds exactly one of `mimetypeTypes`, and
  ///   `SniffedType.zip` when it is deflated, names anything else or is cut off. Its `META-INF/`,
  ///   where ODF and EPUB keep their manifest, and any OPC entry count for nothing.
  /// - Otherwise a `META-INF/` entry makes it `SniffedType.jar`. OPC entries make it OOXML,
  ///   narrowed by its part folder when exactly one of `word/`, `xl/` and `ppt/` appears.
  /// - Anything else, part folders that disagree included, is `SniffedType.zip`.
  ///
  /// The sender chooses the entry names and their order, so this tells honest files apart and is
  /// no defence: an APK can put `[Content_Types].xml` or `mimetype` first and its own entries
  /// past the head.
  private static func zipType(_ bytes: [UInt8]) -> SniffedType {
    let seen = zipEntriesSeen(bytes)
    if seen & seenApp != 0 { return .apk }
    if zipEntryNameIs(bytes, 0, mimetypeEntry) { return mimetypeEntryType(bytes) }
    return containerType(seen)
  }

  /// What the entry names in the head show, as `seen` bits.
  ///
  /// The walk follows each entry's compressed size, and scans for the next header when the size
  /// is in a data descriptor or ZIP64 field. It stops at a header that does not fit the head.
  private static func zipEntriesSeen(_ bytes: [UInt8]) -> Int {
    var seen = 0
    var offset = 0
    while offset <= bytes.count - zipHeaderSize && isZipLocalHeader(bytes, offset) {
      let nameStart = offset + zipHeaderSize
      let nameLength = littleEndianShort(bytes, offset + zipNameLength)
      if nameStart + nameLength > bytes.count { break }
      seen |= entrySeen(bytes, nameStart, nameLength)

      let dataStart = nameStart + nameLength + littleEndianShort(bytes, offset + zipExtraLength)
      let compressedSize = littleEndianInt(bytes, offset + zipCompressedSize)
      let sizeKnown =
        littleEndianShort(bytes, offset + zipFlags) & zipDataDescriptor == 0
        && compressedSize != zip64Size
      offset =
        sizeKnown
        ? min(dataStart + compressedSize, bytes.count) : nextZipLocalHeader(bytes, dataStart)
    }
    return seen
  }

  /// The type the stored first entry `mimetype` names, or `SniffedType.zip`.
  private static func mimetypeEntryType(_ bytes: [UInt8]) -> SniffedType {
    guard littleEndianShort(bytes, zipMethod) == zipStored else { return .zip }
    let start = zipHeaderSize + mimetypeEntry.utf8.count + littleEndianShort(bytes, zipExtraLength)
    let length = littleEndianInt(bytes, zipCompressedSize)
    return mimetypeTypes.first { type in
      length == type.mediaType.utf8.count && regionIsAscii(bytes, start, type.mediaType)
    } ?? .zip
  }

  private static func entrySeen(_ bytes: [UInt8], _ start: Int, _ length: Int) -> Int {
    if nameIs(bytes, start, length, "AndroidManifest.xml") || isDexName(bytes, start, length) {
      return seenApp
    }
    if nameStartsWith(bytes, start, length, "META-INF/") { return seenJava }
    if nameIs(bytes, start, length, contentTypesEntry)
      || opcFolders.contains(where: { nameStartsWith(bytes, start, length, $0) })
    {
      return seenOpc
    }
    if nameStartsWith(bytes, start, length, "word/") { return seenWord }
    if nameStartsWith(bytes, start, length, "xl/") { return seenSheet }
    if nameStartsWith(bytes, start, length, "ppt/") { return seenSlides }
    return 0
  }

  /// A container with nothing of an app and no first entry `mimetype`, by the entries `seen`.
  private static func containerType(_ seen: Int) -> SniffedType {
    if seen & seenJava != 0 { return .jar }
    if seen & seenOpc == 0 { return .zip }
    switch seen & seenParts {
    case 0: return .ooxml
    case seenWord: return .docx
    case seenSheet: return .xlsx
    case seenSlides: return .pptx
    default: return .zip
    }
  }

  /// The offset of the next local file header at or after `from`, or the end of `bytes`.
  private static func nextZipLocalHeader(_ bytes: [UInt8], _ from: Int) -> Int {
    var index = from
    while index <= bytes.count - 4 {
      if isZipLocalHeader(bytes, index) { return index }
      index += 1
    }
    return bytes.count
  }

  /// `classes.dex`, `classes2.dex` and so on, at the root.
  private static func isDexName(_ bytes: [UInt8], _ start: Int, _ length: Int) -> Bool {
    let prefix = "classes"
    let suffix = ".dex"
    let digits = length - prefix.utf8.count - suffix.utf8.count
    guard digits >= 0, nameStartsWith(bytes, start, length, prefix),
      regionIsAscii(bytes, start + length - suffix.utf8.count, suffix)
    else { return false }
    let digitsStart = start + prefix.utf8.count
    return bytes[digitsStart..<digitsStart + digits].allSatisfy { (0x30...0x39).contains($0) }
  }

  private static func isZipLocalHeader(_ bytes: [UInt8], _ index: Int) -> Bool {
    index + 4 <= bytes.count && bytes[index] == 0x50 && bytes[index + 1] == 0x4B
      && bytes[index + 2] == 0x03 && bytes[index + 3] == 0x04
  }

  /// Whether the local file header at `offset` fits in this head and names `name`.
  private static func zipEntryNameIs(_ bytes: [UInt8], _ offset: Int, _ name: String) -> Bool {
    offset + zipHeaderSize <= bytes.count
      && nameIs(
        bytes, offset + zipHeaderSize, littleEndianShort(bytes, offset + zipNameLength), name)
  }

  private static func nameIs(_ bytes: [UInt8], _ start: Int, _ length: Int, _ name: String) -> Bool
  {
    length == name.utf8.count && regionIsAscii(bytes, start, name)
  }

  private static func nameStartsWith(
    _ bytes: [UInt8],
    _ start: Int,
    _ length: Int,
    _ prefix: String
  ) -> Bool {
    length >= prefix.utf8.count && regionIsAscii(bytes, start, prefix)
  }

  /// Whether the bytes from `start` are the ASCII `text`, all of it inside `bytes`.
  private static func regionIsAscii(_ bytes: [UInt8], _ start: Int, _ text: String) -> Bool {
    let text = text.utf8
    guard start >= 0, start + text.count <= bytes.count else { return false }
    return bytes[start..<start + text.count].elementsEqual(text)
  }

  private static func littleEndianShort(_ bytes: [UInt8], _ index: Int) -> Int {
    Int(bytes[index]) | Int(bytes[index + 1]) << 8
  }

  /// Four bytes, little-endian, as an unsigned value: Android's `Long`, which never overflows.
  private static func littleEndianInt(_ bytes: [UInt8], _ index: Int) -> Int {
    littleEndianShort(bytes, index) | littleEndianShort(bytes, index + 2) << 16
  }

  /// An ISO base media file by its major brand; an unknown brand is `SniffedType.unknown`.
  private static func isoBrandType(_ brand: String?) -> SniffedType {
    guard let brand else { return .unknown }
    if mp4Brands.contains(brand) { return .mp4 }
    if m4aBrands.contains(brand) { return .m4a }
    if heifBrands.contains(brand) { return .heif }
    if avifBrands.contains(brand) { return .avif }
    if brand == quickTimeBrand { return .quicktime }
    return .unknown
  }

  // MARK: - Markup

  /// HTML, SVG or other XML, read case-insensitively after a UTF-8 BOM and whitespace.
  ///
  /// Android upper-cases the rest of the head, read as ISO 8859-1, with `uppercase(Locale.ROOT)`
  /// and matches ASCII patterns in that text. The only ISO 8859-1 letters whose upper case is
  /// ASCII are `a` to `z`, and `ß`, which becomes `SS`: no pattern holds `SS`, and an `S` where a
  /// tag ends or where `<svg` must be followed by white space, `>` or `/` matches neither. So the
  /// patterns are matched here on the bytes, with `a` to `z` read as `A` to `Z`, which gives the
  /// same answers.
  private static func markupType(_ bytes: [UInt8]) -> SniffedType? {
    var start = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
    while start < bytes.count && isWhitespaceByte(bytes[start]) { start += 1 }
    guard start < bytes.count, bytes[start] == UInt8(ascii: "<") else { return nil }

    if startsUppercased(bytes, start, "<SVG") && isTagEnd(bytes, start + 4) { return .svg }
    if startsUppercased(bytes, start, "<!DOCTYPE SVG") { return .svg }
    for tag in htmlTags
    where startsUppercased(bytes, start, tag) && isTagEnd(bytes, start + tag.utf8.count) {
      return .html
    }
    if startsUppercased(bytes, start, "<?XML") {
      return hasSvgRoot(bytes, from: start) ? .svg : .xml
    }
    return nil
  }

  /// An `<svg` element anywhere in an XML document's head: Android's `Regex("<SVG[\\s>/]")` on
  /// the upper-cased text. ART's regular expressions are ICU's, whose `\s` is Unicode's
  /// White_Space; in ISO 8859-1 that is tab, line feed, line tabulation, form feed, carriage
  /// return, space, NEL (0x85) and the no-break space (0xA0).
  private static func hasSvgRoot(_ bytes: [UInt8], from start: Int) -> Bool {
    var index = start
    while index + 4 < bytes.count {
      if startsUppercased(bytes, index, "<SVG") && svgRootEnds.contains(bytes[index + 4]) {
        return true
      }
      index += 1
    }
    return false
  }

  private static let svgRootEnds: Set<UInt8> = [
    0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0x85, 0xA0, UInt8(ascii: ">"), UInt8(ascii: "/"),
  ]

  /// Whether the bytes from `start`, `a` to `z` read as upper case, are the ASCII `pattern`.
  private static func startsUppercased(_ bytes: [UInt8], _ start: Int, _ pattern: String) -> Bool {
    let pattern = pattern.utf8
    guard start + pattern.count <= bytes.count else { return false }
    return bytes[start..<start + pattern.count].lazy.map(asciiUppercased).elementsEqual(pattern)
  }

  private static func asciiUppercased(_ byte: UInt8) -> UInt8 {
    (0x61...0x7A).contains(byte) ? byte - 0x20 : byte
  }

  /// Whether the byte at `index` ends a tag: a space, `>`, a tab, a line feed, a carriage return
  /// or `/`.
  private static func isTagEnd(_ bytes: [UInt8], _ index: Int) -> Bool {
    guard index < bytes.count else { return false }
    return tagEnds.contains(bytes[index])
  }

  private static let tagEnds: Set<UInt8> = [0x20, UInt8(ascii: ">"), 0x09, 0x0A, 0x0D, 0x2F]

  /// WHATWG MIME Sniffing "binary data bytes": controls that plain text never holds.
  private static func isBinaryByte(_ value: UInt8) -> Bool {
    (0x00...0x08).contains(value) || value == 0x0B || (0x0E...0x1A).contains(value)
      || (0x1C...0x1F).contains(value)
  }

  private static func isWhitespaceByte(_ value: UInt8) -> Bool {
    value == 0x09 || value == 0x0A || value == 0x0C || value == 0x0D || value == 0x20
  }

  /// The `length` bytes at `offset` read as ISO 8859-1, one character a byte, or nil when `bytes`
  /// ends first.
  private static func latin1(_ bytes: [UInt8], _ offset: Int, _ length: Int) -> String? {
    guard bytes.count >= offset + length else { return nil }
    var scalars = String.UnicodeScalarView()
    for byte in bytes[offset..<offset + length] { scalars.append(Unicode.Scalar(byte)) }
    return String(scalars)
  }
}
