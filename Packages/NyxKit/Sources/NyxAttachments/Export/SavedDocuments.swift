import NyxBlobCrypto
import NyxDomain
import NyxL10n
import NyxProtocol

/// The document "Save to device" creates (`docs/protocols/attachments.md`, "Descriptor:
/// `navia-media/1.0/attachment`"), named and typed by what the item's bytes are, as the gateway
/// names a download. Pure: it reads nothing.
///
/// - **The type** is the claimed one when the bytes confirm it (`MediaSniffer.matchesClaim`), so a
///   voice note whose MP4 brand confirms `audio/mp4` stays `m4a` and an OOXML package confirms the
///   document type it claims, and the sniffed one otherwise. A type on the gateway's list
///   (`extensions`) gives the extension and is the type the document is created as. Any other is
///   saved as `.bin`, of type `application/octet-stream`: HTML, SVG, XML, apps and Java archives,
///   whose extension would hand the bytes to a browser or an installer; GIF, WebP, HEIF, AVIF and
///   QuickTime, which no Nyx sender makes and which file managers decode for a preview unasked; an
///   OOXML package whose head shows no part folder; and unknown bytes.
/// - **The stem** is the sanitised name without its extension and without every extension of a
///   known type before it (`borrowedExtensions`), so `invoice.pdf` holding HTML lands as
///   `invoice.bin` and `report.pdf.exe` holding a ZIP as `report.zip`. An extension is the part
///   after the name's last dot when it is 1 to 16 ASCII letters and digits, a letter among them; a
///   dot inside a name otherwise stays (`minutes.v2.pdf`, `Meeting 10.30`). The part before the
///   first dot always stays, as the gateway keeps it. An item without a name takes its kind's word
///   in the app's language (`word(of:)`, `Nyx photo`), as a shared copy of it does, and so does a
///   name stripping would leave empty, which a sanitised name never is.
/// - **A name that already says its type** stays as sent: one whose only extension, in any case, is
///   the type's own (`REPORT.PDF` and `photo.jpeg` holding what they say).
///
/// The result is sanitised again, so a stem that gains an extension stays within the attachments
/// protocol's limits. That cut keeps the extension and shortens the stem, which can then end on a
/// borrowed extension that was followed by more before (`….exebc.x` cut to `….exe`), so the stem is
/// stripped of those once more after it. Stripping only shortens the name, so it stays within the
/// limits.
///
/// Names are cut at their dots and compared as Kotlin does, by UTF-16 code units.
enum SavedDocuments {
  /// The extension of a type off the gateway's list.
  static let unknownExtension = "bin"

  /// The type a `.bin` document is created as.
  static let unknownMediaType = "application/octet-stream"

  /// The gateway's list (`SniffedType::extension` there): the types a save keeps, by their
  /// extension.
  private static let extensions: [SniffedType: String] = [
    .jpeg: "jpg",
    .png: "png",
    .mp4: "mp4",
    .m4a: "m4a",
    .pdf: "pdf",
    .zip: "zip",
    .docx: "docx",
    .xlsx: "xlsx",
    .pptx: "pptx",
    .odt: "odt",
    .ods: "ods",
    .odp: "odp",
    .odg: "odg",
    .epub: "epub",
    .text: "txt",
  ]

  /// The other spellings of a list type's extension that a name keeps as sent.
  private static let otherSpellings: [CodeUnitKey: Set<CodeUnitKey>] = [
    CodeUnitKey("jpg"): [CodeUnitKey("jpeg")]
  ]

  /// The extensions a name can borrow to look like another type: every one a file may not end in
  /// to go to another app (`ExportPolicy.forbiddenExtensions`), documents, pictures, sound and
  /// video, archives and disk images, and the programs and scripts of desktop systems. Each is
  /// stripped wherever it ends the stem, so `report.pdf.exe` and `report.exe.pdf` lose both. Words
  /// that are often part of a name, as `com` in `www.example.com.pdf`, are left off.
  private static let borrowedExtensions: Set<CodeUnitKey> = Set(
    (ExportPolicy.forbiddenExtensions + [
      unknownExtension,
      // Documents
      "pdf", "txt", "rtf", "csv", "tsv", "json", "doc", "docx", "docm", "dot", "dotx", "dotm",
      "xls", "xlsx", "xlsm", "xlsb", "xlt", "xltx", "xltm", "ppt", "pptx", "pptm", "pps", "ppsx",
      "ppsm", "pot", "potx", "potm", "odt", "ods", "odp", "odg", "odf", "ott", "ots", "otp", "xps",
      // Pictures, sound and video
      "jpg", "jpeg", "jpe", "jfif", "png", "gif", "webp", "heic", "heif", "avif", "bmp", "tif",
      "tiff", "ico", "psd", "mp3", "mp4", "m4a", "m4b", "m4v", "mov", "avi", "mkv", "webm", "wav",
      "ogg", "oga", "ogv", "opus", "flac", "aac", "amr", "3gp", "wma", "wmv", "mpg", "mpeg",
      // Archives and disk images
      "iso", "dmg", "vhd", "vhdx",
      // Programs and scripts
      "exe", "msi", "msix", "appx", "dll", "bat", "cmd", "scr", "pif", "cpl", "hta", "lnk", "reg",
      "vbs", "vbe", "jse", "wsf", "wsh", "ps1", "psm1", "sh", "deb", "rpm",
    ]).map(CodeUnitKey.init))

  /// The words an item without a file name is named by, shared or saved: "Nyx photo" in English.
  static func word(of kind: AttachmentKind) -> String {
    switch kind {
    case .image: L10n.string(.attachmentShareNamePhoto)
    case .video: L10n.string(.attachmentShareNameVideo)
    case .voice: L10n.string(.attachmentShareNameVoice)
    case .file: L10n.string(.attachmentShareNameFile)
    }
  }

  /// The document a save of an item claimed as `claimedType`, whose bytes sniffed as `sniffedType`
  /// and which is named `filename` (nil or blank for none), creates. `kindWord` is the `word(of:)`
  /// its kind, which names it when its own name cannot.
  static func of(
    claimedType: String, sniffedType: SniffedType, filename: String?, kindWord: String
  ) -> SaveDocument {
    let type = typeOf(claimedType, sniffedType)
    let fileExtension = extensions[type]
    let mediaType = fileExtension == nil ? unknownMediaType : type.mediaType
    let savedExtension = fileExtension ?? unknownExtension

    let name = filename.flatMap { KotlinText.isBlank($0) ? nil : FilenameSanitizer.sanitize($0) }
    if let name, saysType(name, savedExtension) {
      return SaveDocument(fileName: name, mediaType: mediaType)
    }
    let stem = name.map(stem).flatMap { $0.isEmpty ? nil : $0 } ?? kindWord
    // The sanitiser keeps the extension and cuts the stem, and the cut can end it on a
    // borrowed extension stripping had looked past (`….exebc` cut to `….exe`): strip again.
    let sanitized = FilenameSanitizer.sanitize("\(stem).\(savedExtension)")
    let cut = lastDot(sanitized).map { before($0, in: sanitized) } ?? sanitized
    let stripped = withoutBorrowedExtensions(cut)
    let kept = stripped.isEmpty ? kindWord : stripped
    return SaveDocument(fileName: "\(kept).\(savedExtension)", mediaType: mediaType)
  }

  /// `name` without its extension and without every borrowed extension that then ends it, with
  /// the whitespace and dots before each trimmed. Empty when nothing is left.
  static func stem(_ name: String) -> String {
    withoutBorrowedExtensions(withoutLastExtension(name, strips: isExtension))
  }

  /// `name` without every borrowed extension that ends it, with the whitespace and dots before
  /// each trimmed.
  private static func withoutBorrowedExtensions(_ name: String) -> String {
    var stem = name
    while true {
      let shorter = withoutLastExtension(stem) {
        borrowedExtensions.contains(CodeUnitKey($0.lowercased()))
      }
      if KotlinText.equals(shorter, stem) { return stem }
      stem = shorter
    }
  }

  /// The claimed type when the bytes confirm it and it is one the sniffer names, the sniffed type
  /// otherwise.
  private static func typeOf(_ claimedType: String, _ sniffedType: SniffedType) -> SniffedType {
    if !MediaSniffer.matchesClaim(claimedType, sniffed: sniffedType) { return sniffedType }
    return SniffedType.allCases.first { KotlinText.equals($0.mediaType, claimedType) }
      ?? sniffedType
  }

  /// Whether `name`'s one extension, in any case, is `fileExtension` or another spelling of it.
  private static func saysType(_ name: String, _ fileExtension: String) -> Bool {
    let withoutOwn = withoutLastExtension(name, strips: isExtension)
    if KotlinText.equals(withoutOwn, name) || !KotlinText.equals(stem(name), withoutOwn) {
      return false
    }
    let own = CodeUnitKey((lastDot(name).map { after($0, in: name) } ?? name).lowercased())
    return own == CodeUnitKey(fileExtension)
      || otherSpellings[CodeUnitKey(fileExtension), default: []].contains(own)
  }

  /// `name` cut before its last dot, and trimmed of the whitespace and dots there, when what
  /// follows that dot `strips`.
  private static func withoutLastExtension(_ name: String, strips: (String) -> Bool) -> String {
    guard let dot = lastDot(name), dot != name.unicodeScalars.startIndex,
      strips(after(dot, in: name))
    else { return name }
    var kept = name.unicodeScalars[..<dot]
    while let last = kept.last, last == "." || AndroidText.isWhitespace(last) {
      kept = kept.dropLast()
    }
    return String(String.UnicodeScalarView(kept))
  }

  /// 1 to 16 ASCII letters and digits, a letter among them.
  private static func isExtension(_ text: String) -> Bool {
    let units = text.utf16
    return (1...FilenameSanitizer.maxKeptExtension).contains(units.count)
      && units.allSatisfy { isAsciiLetter($0) || (0x30...0x39).contains($0) }
      && units.contains(where: isAsciiLetter)
  }

  private static func isAsciiLetter(_ unit: UInt16) -> Bool {
    (0x41...0x5A).contains(unit) || (0x61...0x7A).contains(unit)
  }

  /// The index of `name`'s last dot, Kotlin's `lastIndexOf('.')`.
  private static func lastDot(_ name: String) -> String.UnicodeScalarView.Index? {
    name.unicodeScalars.lastIndex(of: ".")
  }

  private static func before(_ dot: String.UnicodeScalarView.Index, in name: String) -> String {
    String(String.UnicodeScalarView(name.unicodeScalars[..<dot]))
  }

  private static func after(_ dot: String.UnicodeScalarView.Index, in name: String) -> String {
    String(String.UnicodeScalarView(name.unicodeScalars[name.unicodeScalars.index(after: dot)...]))
  }
}
