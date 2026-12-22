import Testing

@testable import NyxBlobCrypto

/// `GenericFilenames` (`docs/protocols/attachments.md`, "Descriptor:
/// `navia-media/1.0/attachment`"). nyx-android has no test of its own for it: its
/// `MessageRepositoryImplAttachmentTest` pins it through the whistle descriptors it sends, and
/// those three names come first here. Every media type and extension is written out as a literal,
/// never taken from `SniffedType` or from the table under test.
struct GenericFilenamesTests {
  @Test("names a whistle file by its sniffed type, then by its claim, as nyx-android's sends do")
  func namesAsNyxAndroidSends() {
    // MessageRepositoryImplAttachmentTest: a file sniffed as a PDF that claims nothing in
    // particular, one whose bytes said nothing that claims plain text, and one never sniffed
    #expect(
      GenericFilenames.document(
        sniffedType: "application/pdf", claimedType: "application/octet-stream") == "document.pdf")
    #expect(
      GenericFilenames.document(sniffedType: "application/octet-stream", claimedType: "text/plain")
        == "document.txt")
    #expect(
      GenericFilenames.document(sniffedType: nil, claimedType: "application/octet-stream")
        == "document.bin")
  }

  @Test("prefers what the bytes sniffed as over what the file claims")
  func prefersTheSniffedType() {
    #expect(
      GenericFilenames.document(sniffedType: "application/zip", claimedType: "application/pdf")
        == "document.zip")
    #expect(
      GenericFilenames.document(sniffedType: "text/html", claimedType: "text/plain")
        == "document.html")
  }

  @Test("gives every sniffed type its extension")
  func givesEverySniffedTypeItsExtension() {
    let extensions = [
      "image/jpeg": "jpg",
      "image/png": "png",
      "image/gif": "gif",
      "image/webp": "webp",
      "image/heif": "heic",
      "image/avif": "avif",
      "video/mp4": "mp4",
      "audio/mp4": "m4a",
      "video/quicktime": "mov",
      "application/pdf": "pdf",
      "application/zip": "zip",
      "application/vnd.openxmlformats-officedocument.wordprocessingml.document": "docx",
      "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet": "xlsx",
      "application/vnd.openxmlformats-officedocument.presentationml.presentation": "pptx",
      "application/vnd.oasis.opendocument.text": "odt",
      "application/vnd.oasis.opendocument.spreadsheet": "ods",
      "application/vnd.oasis.opendocument.presentation": "odp",
      "application/vnd.oasis.opendocument.graphics": "odg",
      "application/epub+zip": "epub",
      "application/vnd.android.package-archive": "apk",
      "application/java-archive": "jar",
      "text/html": "html",
      "image/svg+xml": "svg",
      "application/xml": "xml",
      "text/plain": "txt",
    ]
    for (type, ext) in extensions {
      #expect(
        GenericFilenames.document(sniffedType: type, claimedType: "application/octet-stream")
          == "document.\(ext)", "\(type)")
    }
    // Each sniffed type but the two with no extension of their own is in the table
    let named = SniffedType.allCases.filter { extensions[$0.mediaType] != nil }
    #expect(named.count == SniffedType.allCases.count - 2)
  }

  @Test("names the claimed legacy office, text and audio types the sniffer has no type for")
  func namesClaimedTypesTheSnifferLacks() {
    let claimed = [
      "application/msword": "doc",
      "application/vnd.ms-excel": "xls",
      "application/vnd.ms-powerpoint": "ppt",
      "application/rtf": "rtf",
      "text/csv": "csv",
      "audio/mpeg": "mp3",
    ]
    for (type, ext) in claimed {
      #expect(
        GenericFilenames.document(sniffedType: nil, claimedType: type) == "document.\(ext)",
        "\(type)")
      #expect(
        GenericFilenames.document(sniffedType: "application/octet-stream", claimedType: type)
          == "document.\(ext)", "\(type)")
    }
  }

  @Test("falls back to bin for a type it has no extension for, generic OOXML included")
  func fallsBackToBin() {
    #expect(
      GenericFilenames.document(
        sniffedType: "application/vnd.openxmlformats-officedocument", claimedType: "application/pdf"
      )
        == "document.bin")
    #expect(
      GenericFilenames.document(sniffedType: nil, claimedType: "application/x-krita")
        == "document.bin")
    // Media types match exactly, as Android's map keys do
    #expect(
      GenericFilenames.document(sniffedType: nil, claimedType: "Application/PDF") == "document.bin")
    #expect(GenericFilenames.document(sniffedType: nil, claimedType: "") == "document.bin")
  }
}
