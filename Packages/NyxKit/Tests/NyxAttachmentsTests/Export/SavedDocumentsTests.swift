import NyxBlobCrypto
import NyxDomain
import NyxProtocol
import Testing

@testable import NyxAttachments

/// The document "Save to device" creates (`docs/protocols/attachments.md`, "Descriptor:
/// `navia-media/1.0/attachment`"): the sanitised stem with the extension and the type of what the
/// bytes are, `.bin` and `application/octet-stream` for a type off the gateway's list, every
/// extension the sender put at the end of the name stripped, and a name that already says its type
/// kept as sent. The port of nyx-android's `SavedDocumentsTest`, case for case.
@Suite("SavedDocuments")
struct SavedDocumentsTests {
  private static let pdf = "application/pdf"
  private static let text = "text/plain"
  private static let zip = "application/zip"
  private static let jpeg = "image/jpeg"
  private static let png = "image/png"
  private static let mp4 = "video/mp4"
  private static let m4a = "audio/mp4"
  private static let epub = "application/epub+zip"
  private static let octet = "application/octet-stream"
  private static let docx =
    "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
  private static let pptx =
    "application/vnd.openxmlformats-officedocument.presentationml.presentation"
  private static let ods = "application/vnd.oasis.opendocument.spreadsheet"

  private func file(_ name: String, _ claimedType: String, _ sniffed: SniffedType) -> SaveDocument {
    SavedDocuments.of(
      claimedType: claimedType, sniffedType: sniffed, filename: name, kindWord: "file")
  }

  /// The words the callers pass, short ones here so a name shows which was taken.
  private static let words: [AttachmentKind: String] = [
    .image: "photo", .video: "video", .voice: "voice-message", .file: "file",
  ]

  private func unnamed(_ kind: AttachmentKind, _ claimedType: String, _ sniffed: SniffedType)
    -> SaveDocument
  {
    SavedDocuments.of(
      claimedType: claimedType, sniffedType: sniffed, filename: nil,
      kindWord: Self.words[kind] ?? "")
  }

  private func doc(_ fileName: String, _ mediaType: String) -> SaveDocument {
    SaveDocument(fileName: fileName, mediaType: mediaType)
  }

  // MARK: - Claimed and sniffed agree

  @Test("should keep the name and the type when the bytes are what the name and the claim say")
  func agree() {
    #expect(file("report.pdf", Self.pdf, .pdf) == doc("report.pdf", Self.pdf))
    #expect(file("notes.txt", Self.text, .text) == doc("notes.txt", Self.text))
    #expect(file("Slides.pptx", Self.pptx, .pptx) == doc("Slides.pptx", Self.pptx))
    #expect(file("Budget.ods", Self.ods, .ods) == doc("Budget.ods", Self.ods))
    #expect(file("photos.zip", Self.zip, .zip) == doc("photos.zip", Self.zip))
    #expect(file("Novel.epub", Self.epub, .epub) == doc("Novel.epub", Self.epub))
    // An OPC package whose head shows no part folder still confirms the OOXML type it claims
    #expect(file("letter.docx", Self.docx, .ooxml) == doc("letter.docx", Self.docx))
  }

  @Test("should keep a dot inside the name that is no type's extension")
  func innerDots() {
    #expect(file("minutes.v2.pdf", Self.pdf, .pdf) == doc("minutes.v2.pdf", Self.pdf))
    #expect(file("John.Smith.CV.pdf", Self.pdf, .pdf) == doc("John.Smith.CV.pdf", Self.pdf))
    #expect(file("Meeting 10.30", Self.text, .text) == doc("Meeting 10.30.txt", Self.text))
    #expect(file("www.example.com.pdf", Self.pdf, .pdf) == doc("www.example.com.pdf", Self.pdf))
  }

  // MARK: - Claimed and sniffed differ

  @Test(
    "should take the sniffed type's extension and type when the bytes are not what the name says")
  func sniffedWins() {
    #expect(file("report.pdf", Self.pdf, .zip) == doc("report.zip", Self.zip))
    #expect(file("scan.jpg", Self.jpeg, .png) == doc("scan.png", Self.png))
    #expect(file("data.csv", "text/csv", .text) == doc("data.txt", Self.text))
    #expect(file("report.qqq", Self.octet, .pdf) == doc("report.pdf", Self.pdf))
  }

  @Test(
    "should save what is off the gateway's list as bin, of no type, even when it claims what it is")
  func offTheList() {
    #expect(file("invoice.pdf", Self.pdf, .html) == doc("invoice.bin", Self.octet))
    #expect(file("page.html", "text/html", .html) == doc("page.bin", Self.octet))
    #expect(file("logo.svg", "image/svg+xml", .svg) == doc("logo.bin", Self.octet))
    #expect(file("feed.xml", "application/xml", .xml) == doc("feed.bin", Self.octet))
    #expect(
      file("app.apk", "application/vnd.android.package-archive", .apk)
        == doc("app.bin", Self.octet))
    #expect(file("tool.jar", "application/java-archive", .jar) == doc("tool.bin", Self.octet))
    #expect(file("party.gif", "image/gif", .gif) == doc("party.bin", Self.octet))
    #expect(file("sticker.webp", "image/webp", .webp) == doc("sticker.bin", Self.octet))
    #expect(file("IMG_0001.HEIC", "image/heic", .heif) == doc("IMG_0001.bin", Self.octet))
    #expect(file("cat.avif", "image/avif", .avif) == doc("cat.bin", Self.octet))
    #expect(file("clip.mov", "video/quicktime", .quicktime) == doc("clip.bin", Self.octet))
    #expect(file("package.zip", Self.zip, .ooxml) == doc("package.bin", Self.octet))
    #expect(file("legacy.doc", "application/msword", .unknown) == doc("legacy.bin", Self.octet))
  }

  // MARK: - The sender's extensions

  @Test("should strip every extension the sender put at the end of the name")
  func stripsExtensions() {
    // A double extension: the ZIP lands as a ZIP, unknown bytes as bin
    #expect(file("report.pdf.exe", Self.pdf, .zip) == doc("report.zip", Self.zip))
    #expect(file("report.pdf.exe", Self.pdf, .unknown) == doc("report.bin", Self.octet))
    // The type's own extension after a borrowed one
    #expect(file("report.exe.pdf", Self.pdf, .pdf) == doc("report.pdf", Self.pdf))
    #expect(file("archive.tar.gz", "application/gzip", .unknown) == doc("archive.bin", Self.octet))
    // Spaces and dots between them do not hide one
    #expect(file("report.pdf .exe", Self.pdf, .zip) == doc("report.zip", Self.zip))
    #expect(file("report.pdf..exe", Self.pdf, .zip) == doc("report.zip", Self.zip))
    // An extension of no known type at the end does not shield a known one before it
    #expect(file("report.pdf.qqq", Self.pdf, .zip) == doc("report.zip", Self.zip))
    // A bidi trick is gone with the sanitiser, and what is left is stripped the same way
    #expect(
      file("invoice\u{202E}fdp.exe", Self.pdf, .unknown) == doc("invoicefdp.bin", Self.octet))
  }

  @Test("should read extensions in any case, and keep the sender's own when it says the type")
  func anyCase() {
    #expect(file("REPORT.PDF", Self.pdf, .pdf) == doc("REPORT.PDF", Self.pdf))
    #expect(file("IMG_0001.JPG", Self.jpeg, .jpeg) == doc("IMG_0001.JPG", Self.jpeg))
    #expect(file("photo.jpeg", Self.jpeg, .jpeg) == doc("photo.jpeg", Self.jpeg))
    #expect(file("REPORT.PDF", Self.pdf, .zip) == doc("REPORT.zip", Self.zip))
    #expect(file("Report.PDF.EXE", Self.pdf, .zip) == doc("Report.zip", Self.zip))
    #expect(file("Report.EXE.PDF", Self.pdf, .pdf) == doc("Report.pdf", Self.pdf))
    #expect(file("dump.BIN", Self.octet, .unknown) == doc("dump.BIN", Self.octet))
  }

  @Test(
    "should keep the first part of a name made of extensions only, which the sanitiser leaves as its stem"
  )
  func extensionsOnly() {
    // The sanitiser trims the leading dot, so ".pdf.exe" arrives as "pdf.exe"
    #expect(file(".pdf.exe", Self.pdf, .zip) == doc("pdf.zip", Self.zip))
    #expect(file("pdf", Self.pdf, .pdf) == doc("pdf.pdf", Self.pdf))
  }

  @Test("should take the kind's word when stripping leaves no stem")
  func emptyStem() {
    // The sanitiser never passes such a name; the fallback is checked on the stem itself
    #expect(SavedDocuments.stem(". .pdf") == "")
    #expect(SavedDocuments.stem("report.pdf.exe") == "report")
    #expect(SavedDocuments.stem("minutes.v2.pdf") == "minutes.v2")
  }

  // MARK: - No filename

  @Test(
    "should name an item without a filename by its kind, with the extension of what its bytes are")
  func unnamedByKind() {
    #expect(unnamed(.image, Self.jpeg, .jpeg) == doc("photo.jpg", Self.jpeg))
    #expect(unnamed(.image, Self.png, .png) == doc("photo.png", Self.png))
    #expect(unnamed(.video, Self.mp4, .mp4) == doc("video.mp4", Self.mp4))
    // Nyx's own voice notes lead with an MP4 brand, which confirms the audio type they claim
    #expect(unnamed(.voice, Self.m4a, .mp4) == doc("voice-message.m4a", Self.m4a))
    #expect(unnamed(.voice, Self.m4a, .m4a) == doc("voice-message.m4a", Self.m4a))
    #expect(unnamed(.file, Self.octet, .unknown) == doc("file.bin", Self.octet))
    #expect(unnamed(.file, Self.pdf, .pdf) == doc("file.pdf", Self.pdf))
  }

  @Test("should name an unnamed item whose bytes are not its claim by what they are")
  func unnamedBySniff() {
    #expect(unnamed(.image, Self.jpeg, .png) == doc("photo.png", Self.png))
    #expect(unnamed(.image, Self.jpeg, .html) == doc("photo.bin", Self.octet))
    #expect(unnamed(.video, Self.mp4, .quicktime) == doc("video.bin", Self.octet))
    #expect(unnamed(.voice, Self.m4a, .zip) == doc("voice-message.zip", Self.zip))
  }

  @Test("should treat a blank filename as none")
  func blankName() {
    for blank in ["  ", ""] {
      #expect(
        SavedDocuments.of(
          claimedType: Self.pdf, sniffedType: .pdf, filename: blank, kindWord: "file")
          == doc("file.pdf", Self.pdf))
    }
  }

  // MARK: - Limits

  @Test("should keep the suggested name within the sanitiser's limits")
  func withinLimits() {
    // Given - a name at the limit with no extension of its own
    let saved = file(
      String(repeating: "a", count: FilenameSanitizer.maxCodePoints), Self.pptx, .pptx)

    // Then - the stem gives way to the extension
    #expect(
      saved.fileName
        == String(repeating: "a", count: FilenameSanitizer.maxCodePoints - ".pptx".count)
        + ".pptx")
    #expect(FilenameSanitizer.sanitize(saved.fileName) == saved.fileName)
  }

  @Test("should strip a borrowed extension the length limit's cut leaves at the end of the stem")
  func lengthCut() {
    // Given - names at the code point limit whose last part but one is a borrowed extension
    // and more, so stripping looks past it; the new extension then cuts it down to that one
    let stem = String(repeating: "a", count: 120)
    let exe = file(stem + ".exebc.x", Self.pdf, .zip)
    let pdf = file(stem + ".pdfbc.x", Self.pdf, .zip)

    // Then - the cut does not bring a double extension back
    #expect(exe == doc(stem + ".zip", Self.zip))
    #expect(pdf == doc(stem + ".zip", Self.zip))
    #expect(FilenameSanitizer.sanitize(exe.fileName) == exe.fileName)
  }

  @Test("should strip a borrowed extension the byte limit's cut leaves at the end of the stem")
  func byteCut() {
    // Given - 254 UTF-8 bytes in 89 code points, which the new extension takes over the byte limit
    let name = String(repeating: "漢", count: 82) + ".exeé.x"
    #expect(FilenameSanitizer.sanitize(name) == name)

    // When
    let saved = file(name, Self.pdf, .zip)

    // Then - the cut to `….exe` is stripped too
    #expect(saved == doc(String(repeating: "漢", count: 82) + ".zip", Self.zip))
    #expect(FilenameSanitizer.sanitize(saved.fileName) == saved.fileName)
  }

  @Test("should never suggest a reserved stem")
  func reservedStem() {
    #expect(file("CON.pdf", Self.pdf, .pdf) == doc("file.pdf", Self.pdf))
    #expect(file("NUL.pdf.exe", Self.pdf, .zip) == doc("file.zip", Self.zip))
  }

  @Test("should keep the name and the type out of its text")
  func description() {
    #expect(String(describing: file("secret plans.pdf", Self.pdf, .pdf)) == "SaveDocument")
  }
}
