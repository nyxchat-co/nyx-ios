/// The name a whistle descriptor gives a file in place of the one the source picked
/// (`docs/protocols/attachments.md`, "Descriptor: `navia-media/1.0/attachment`"): `document.<ext>`,
/// the extension from the type the file's bytes sniffed as, or from the type it claims when the
/// bytes said nothing, and `bin` for a type with no extension here. Images and voice notes carry no
/// `filename` member at all, which the attachments protocol allows: it is optional, and meaningful
/// for a file only.
public enum GenericFilenames {
  /// The stem every generic file name has.
  public static let documentStem = "document"

  /// The extension of a type this table does not know.
  public static let unknownExtension = "bin"

  /// `document.<ext>` for a file whose bytes sniffed as `sniffedType` and which claims
  /// `claimedType`, both media types.
  public static func document(sniffedType: String?, claimedType: String) -> String {
    let type = sniffedType.flatMap { $0 == SniffedType.unknown.mediaType ? nil : $0 } ?? claimedType
    return "\(documentStem).\(extensions[type] ?? unknownExtension)"
  }

  private static let extensions: [String: String] = [
    SniffedType.jpeg.mediaType: "jpg",
    SniffedType.png.mediaType: "png",
    SniffedType.gif.mediaType: "gif",
    SniffedType.webp.mediaType: "webp",
    SniffedType.heif.mediaType: "heic",
    SniffedType.avif.mediaType: "avif",
    SniffedType.mp4.mediaType: "mp4",
    SniffedType.m4a.mediaType: "m4a",
    SniffedType.quicktime.mediaType: "mov",
    SniffedType.pdf.mediaType: "pdf",
    SniffedType.zip.mediaType: "zip",
    SniffedType.docx.mediaType: "docx",
    SniffedType.xlsx.mediaType: "xlsx",
    SniffedType.pptx.mediaType: "pptx",
    SniffedType.odt.mediaType: "odt",
    SniffedType.ods.mediaType: "ods",
    SniffedType.odp.mediaType: "odp",
    SniffedType.odg.mediaType: "odg",
    SniffedType.epub.mediaType: "epub",
    SniffedType.apk.mediaType: "apk",
    SniffedType.jar.mediaType: "jar",
    SniffedType.html.mediaType: "html",
    SniffedType.svg.mediaType: "svg",
    SniffedType.xml.mediaType: "xml",
    SniffedType.text.mediaType: "txt",
    "application/msword": "doc",
    "application/vnd.ms-excel": "xls",
    "application/vnd.ms-powerpoint": "ppt",
    "application/rtf": "rtf",
    "text/csv": "csv",
    "audio/mpeg": "mp3",
  ]
}
