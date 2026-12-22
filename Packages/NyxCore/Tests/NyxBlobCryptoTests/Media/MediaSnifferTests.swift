import NyxFixtures
import NyxProtocol
import Testing

@testable import NyxBlobCrypto

/// The port of nyx-android's `MediaSnifferTest` (`docs/protocols/attachments.md`, "On the device"):
/// the magic numbers, the ZIP containers and the inline-rendering allowlist, case for case. Its
/// three JPEG header cases are `JpegFrameTests` in NyxProtocolTests, beside `JpegFrame.read`.
///
/// Android builds its `zipped` and `odf` archives with `java.util.zip.ZipOutputStream`; `zip(…)`
/// here lays them out as that class does, with stored deflate blocks for its compressed data and
/// a zero time where it writes the clock.
struct MediaSnifferTests {
  private static let odtType = "application/vnd.oasis.opendocument.text"
  private static let docxType =
    "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
  private static let xlsxType = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
  private static let pptxType =
    "application/vnd.openxmlformats-officedocument.presentationml.presentation"

  private static let zipTypes: Set<SniffedType> = [
    .zip, .docx, .xlsx, .pptx, .ooxml, .odt, .ods, .odp, .odg, .epub, .apk, .jar,
  ]

  // MARK: - Magic numbers

  @Test("should recognise JPEG and PNG")
  func recognisesJpegAndPng() {
    #expect(sniff(TestJpeg.header(width: 640, height: 480)) == .jpeg)
    #expect(
      sniff([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0x0D] + ascii("IHDR")) == .png
    )
  }

  @Test("should recognise WebP and GIF")
  func recognisesWebpAndGif() {
    #expect(sniff(ascii("RIFF") + [0x24, 0, 0, 0] + ascii("WEBPVP8 ")) == .webp)
    #expect(sniff(ascii("GIF87a") + [1, 0, 1, 0]) == .gif)
    #expect(sniff(ascii("GIF89a") + [1, 0, 1, 0]) == .gif)
    #expect(sniff(ascii("RIFF") + [0x24, 0, 0, 0] + ascii("WAVEfmt ")) == .unknown)
  }

  @Test("should recognise MP4 by its ftyp box and tell M4A and HEIF apart by the brand")
  func recognisesMp4ByItsBrand() {
    #expect(sniff(ftyp("isom")) == .mp4)
    #expect(sniff(ftyp("mp42")) == .mp4)
    #expect(sniff(ftyp("avc1")) == .mp4)
    #expect(sniff(ftyp("M4A ")) == .m4a)
    #expect(sniff(ftyp("heic")) == .heif)
    #expect(sniff(ftyp("mif1")) == .heif)
    #expect(sniff(ftyp("avif")) == .avif)
    #expect(sniff(ftyp("qt  ")) == .quicktime)
    #expect(sniff(ftyp("zzzz")) == .unknown)
  }

  @Test("should recognise PDF and ZIP")
  func recognisesPdfAndZip() {
    #expect(sniff(ascii("%PDF-1.7\n%âã")) == .pdf)
    #expect(sniff([0x50, 0x4B, 0x03, 0x04, 0x14, 0x00]) == .zip)
    #expect(sniff([0x50, 0x4B, 0x05, 0x06] + zeros(18)) == .zip)
  }

  // MARK: - ZIP containers

  @Test("should recognise ODF documents and EPUB by their stored mimetype entry")
  func recognisesOdfAndEpub() {
    let cases: [(String, SniffedType)] = [
      (Self.odtType, .odt),
      ("application/vnd.oasis.opendocument.spreadsheet", .ods),
      ("application/vnd.oasis.opendocument.presentation", .odp),
      ("application/vnd.oasis.opendocument.graphics", .odg),
      ("application/epub+zip", .epub),
    ]
    for (mimetype, expected) in cases {
      #expect(sniff(odf(mimetype)) == expected, "\(mimetype)")
    }
  }

  @Test("should read the mimetype entry after an extra field")
  func readsMimetypeAfterExtraField() {
    let timestamp: [UInt8] = [0x55, 0x54, 0x05, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00]
    let odt =
      entry("mimetype", ascii(Self.odtType), method: TestZip.stored, extra: timestamp)
      + entry("content.xml", deflated(300))

    #expect(sniff(odt) == .odt)
  }

  @Test("should call a ZIP whose mimetype entry is unknown, deflated or cut off a ZIP")
  func callsBadMimetypeEntriesAZip() {
    // Each of these keeps its manifest in META-INF/, which makes no Java archive here
    #expect(sniff(odf("application/x-krita")) == .zip)
    #expect(sniff(odf("application/vnd.oasis.opendocument.text-template")) == .zip)
    #expect(sniff(odf("\(Self.odtType)\n")) == .zip)
    #expect(sniff(odf(Self.odtType, stored: false)) == .zip)

    let odt = odf(Self.odtType)
    #expect(
      MediaSniffer.sniff(odt, length: 30 + "mimetype".count + Self.odtType.count - 1) == .zip)
  }

  @Test("should call an archive with an app's entries an APK behind a first mimetype entry")
  func callsAnAppBehindMimetypeAnApk() {
    // Given apps whose first entry is named mimetype: deflated, stored with a type no ODF
    // document has, and stored with the ODF text type
    let deflatedFirst =
      entry("mimetype", ascii(Self.odtType), method: TestZip.deflated)
      + entry("AndroidManifest.xml", deflated(400)) + entry("classes.dex", deflated(900))
    let unknownFirst =
      entry("mimetype", ascii("application/x-krita"), method: TestZip.stored)
      + entry("META-INF/MANIFEST.MF", deflated(60)) + entry("classes.dex", deflated(900))
    let odtFirst =
      entry("mimetype", ascii(Self.odtType), method: TestZip.stored)
      + entry("content.xml", deflated(300)) + entry("AndroidManifest.xml", deflated(400))

    // When / Then
    #expect(sniff(deflatedFirst) == .apk)
    #expect(sniff(unknownFirst) == .apk)
    #expect(sniff(odtFirst) == .apk)
    #expect(!MediaSniffer.matchesClaim(Self.odtType, sniffed: sniff(odtFirst)))
    #expect(!MediaSniffer.matchesClaim("application/zip", sniffed: sniff(deflatedFirst)))
  }

  @Test("should count neither Java nor OPC entries behind a first mimetype entry")
  func countsNeitherJavaNorOpcBehindMimetype() {
    // ODF and EPUB keep their manifest in META-INF/, so behind a mimetype entry it names no
    // Java archive, and OPC entries name no Office document
    let java =
      entry("mimetype", ascii("application/java-archive"), method: TestZip.stored)
      + entry("META-INF/MANIFEST.MF", deflated(60)) + entry("com/nyx/Main.class", deflated(300))
    let opc =
      entry("mimetype", ascii("application/x-krita"), method: TestZip.stored)
      + entry("[Content_Types].xml", deflated(400)) + entry("word/document.xml", deflated(900))
    let odtWithOpc =
      entry("mimetype", ascii(Self.odtType), method: TestZip.stored)
      + entry("[Content_Types].xml", deflated(400)) + entry("META-INF/manifest.xml", deflated(200))
    let epub =
      entry("mimetype", ascii("application/epub+zip"), method: TestZip.stored)
      + entry("META-INF/container.xml", deflated(250)) + entry("OEBPS/content.opf", deflated(600))

    #expect(sniff(java) == .zip)
    #expect(sniff(opc) == .zip)
    #expect(sniff(odtWithOpc) == .odt)
    #expect(sniff(epub) == .epub)
  }

  @Test("should recognise OOXML documents whichever part comes first")
  func recognisesOoxmlWhicheverPartComesFirst() {
    // Word: [Content_Types].xml first, sizes in the local headers
    let word =
      entry("[Content_Types].xml", deflated(400)) + entry("_rels/.rels", deflated(240))
      + entry("word/document.xml", deflated(900))
    // LibreOffice: _rels/.rels first; java.util.zip puts the sizes in data descriptors
    let libreOffice = zipped(
      "_rels/.rels", "docProps/core.xml", "docProps/app.xml", "word/document.xml",
      "word/styles.xml", "[Content_Types].xml")
    // openpyxl: docProps/ first, [Content_Types].xml last
    let openpyxl = zipped(
      "docProps/app.xml", "docProps/core.xml", "xl/theme/theme1.xml", "xl/worksheets/sheet1.xml",
      "xl/workbook.xml", "_rels/.rels", "[Content_Types].xml")
    let slides =
      entry("[Content_Types].xml", deflated(700)) + entry("_rels/.rels", deflated(240))
      + entry("ppt/presentation.xml", deflated(600))

    #expect(sniff(word) == .docx)
    #expect(sniff(libreOffice) == .docx)
    #expect(sniff(openpyxl) == .xlsx)
    #expect(sniff(slides) == .pptx)
  }

  @Test("should call an OPC package whose head names no part a generic OOXML document")
  func callsAPartlessOpcPackageOoxml() {
    let docx =
      entry("[Content_Types].xml", deflated(400))
      + entry("docProps/thumbnail.jpeg", zeros(MediaSniffer.headSize), method: TestZip.stored)
      + entry("word/document.xml", deflated(900))

    #expect(sniff(docx) == .ooxml)
  }

  @Test("should follow a ZIP64 size to the next header")
  func followsAZip64Size() {
    let docx =
      entry("[Content_Types].xml", deflated(400), compressedSize: 0xFFFF_FFFF)
      + entry("word/document.xml", deflated(900))

    #expect(sniff(docx) == .docx)
  }

  @Test("should call an archive of code an APK or a JAR whatever else it holds")
  func callsCodeAnApkOrAJar() {
    #expect(sniff(zipped("AndroidManifest.xml", "classes.dex", "resources.arsc")) == .apk)
    #expect(
      sniff(zipped("META-INF/MANIFEST.MF", "META-INF/CERT.RSA", "AndroidManifest.xml")) == .apk)
    #expect(sniff(zipped("res/layout/main.xml", "classes2.dex")) == .apk)
    #expect(
      sniff(zipped("[Content_Types].xml", "AndroidManifest.xml", "word/document.xml")) == .apk)
    #expect(sniff(zipped("META-INF/MANIFEST.MF", "com/nyx/Main.class")) == .jar)
    #expect(sniff(zipped("[Content_Types].xml", "META-INF/MANIFEST.MF", "xl/workbook.xml")) == .jar)
  }

  @Test("should keep any other ZIP a ZIP")
  func keepsAnyOtherZipAZip() {
    #expect(sniff(zipped("photos/beach.jpg", "notes.txt")) == .zip)
    // a folder named word, with nothing of an OPC package
    #expect(sniff(zipped("word/notes.txt", "word/draft.txt")) == .zip)
    // part folders that disagree
    #expect(sniff(zipped("[Content_Types].xml", "word/document.xml", "xl/workbook.xml")) == .zip)
    // names that only look like an app's
    #expect(sniff(zipped("classesX.dex", "assets/classes.dex", "AndroidManifest.xml.bak")) == .zip)
    #expect(sniff([0x50, 0x4B, 0x05, 0x06] + zeros(18)) == .zip)
  }

  @Test("should classify a package by the names it shows in its head")
  func classifiesByTheNamesInTheHead() {
    // An APK can name [Content_Types].xml first and keep its own entries past the head. The
    // sniff then says OOXML; the allowlist of claimed types in the attachments protocol is what
    // keeps it from other apps.
    let disguised =
      entry("[Content_Types].xml", deflated(400))
      + entry("assets/padding.bin", zeros(MediaSniffer.headSize), method: TestZip.stored)
      + entry("AndroidManifest.xml", deflated(900)) + entry("classes.dex", deflated(900))
    // A first mimetype entry hides it the same way
    let asOdt =
      entry("mimetype", ascii(Self.odtType), method: TestZip.stored)
      + entry("assets/padding.bin", zeros(MediaSniffer.headSize), method: TestZip.stored)
      + entry("classes.dex", deflated(900))

    #expect(sniff(disguised) == .ooxml)
    #expect(sniff(asOdt) == .odt)
  }

  @Test("should stop at a cut-off or malformed header without reading past the head")
  func stopsAtCutOffOrMalformedHeaders() {
    let archives = [
      odf(Self.odtType),
      zipped("_rels/.rels", "word/document.xml", "[Content_Types].xml"),
      entry("[Content_Types].xml", deflated(400)) + entry("xl/workbook.xml", deflated(400)),
      zipped("AndroidManifest.xml", "classes.dex"),
      entry(
        "mimetype", ascii(Self.odtType), method: TestZip.stored,
        extra: [0x55, 0x54, 0x01, 0x00, 0x00]),
    ]
    for archive in archives {
      for length in TestZip.localSignature.count...archive.count {
        #expect(
          Self.zipTypes.contains(MediaSniffer.sniff(archive, length: length)),
          "\(length) of \(archive.count)")
      }
    }

    var endlessName = entry("[Content_Types].xml", deflated(40))
    endlessName[26] = 0xFF
    endlessName[27] = 0xFF
    #expect(sniff(endlessName) == .zip)
    let endlessData =
      entry("[Content_Types].xml", deflated(40), compressedSize: 0x7FFF_FFFF)
      + entry("word/document.xml", deflated(40))
    #expect(sniff(endlessData) == .ooxml)
    var endlessExtra = entry("_rels/.rels", deflated(40))
    endlessExtra[28] = 0xFF
    endlessExtra[29] = 0xFF
    #expect(sniff(endlessExtra) == .ooxml)
  }

  // MARK: - Markup and text

  @Test("should recognise HTML however it is dressed")
  func recognisesHtmlHoweverDressed() {
    let documents = [
      "<!DOCTYPE html><html>",
      "<!doctype HTML>",
      "   \n\t<html lang=\"en\">",
      "<HEAD>",
      "<script>alert(1)</script>",
      "<iframe src=x>",
      "<body onload=x>",
      "<!-- hi -->",
      "<a href=x>",
      "<p>",
    ]
    for document in documents {
      #expect(sniff(ascii(document)) == .html, "\(document)")
    }
    #expect(sniff([0xEF, 0xBB, 0xBF] + ascii("<html>")) == .html)
  }

  @Test("should recognise SVG and XML")
  func recognisesSvgAndXml() {
    #expect(sniff(ascii("<svg xmlns=\"http://www.w3.org/2000/svg\">")) == .svg)
    #expect(sniff(ascii("<?xml version=\"1.0\"?>\n<!-- x -->\n<svg width=\"1\">")) == .svg)
    #expect(sniff(ascii("<!DOCTYPE svg PUBLIC \"-//W3C//DTD SVG 1.1//EN\">")) == .svg)
    #expect(sniff(ascii("<?xml version='1.0'?><note/>")) == .xml)
  }

  @Test("should call plain text text and binary noise unknown")
  func callsTextTextAndNoiseUnknown() {
    #expect(sniff(ascii("Meeting notes\r\n- item one\n")) == .text)
    #expect(sniff(Array("Белешке о састанку".utf8)) == .text)
    #expect(sniff([0x00, 0x01, 0x02, 0x03]) == .unknown)
    #expect(sniff(ascii("almost text") + [0x1C]) == .unknown)
    // ESC is not a binary byte: text with terminal colours is still text
    #expect(sniff(ascii("coloured ") + [0x1B] + ascii("[31mred")) == .text)
    #expect(sniff([]) == .unknown)
  }

  @Test("should not guess at UTF-16 text")
  func doesNotGuessAtUtf16() {
    let littleEndian = "<html>".utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
    let bigEndian = "<html>".utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }

    #expect(sniff([0xFF, 0xFE] + littleEndian) == .unknown)
    #expect(sniff([0xFE, 0xFF] + bigEndian) == .unknown)
  }

  @Test("should go by the first bytes of a polyglot")
  func goesByTheFirstBytesOfAPolyglot() {
    #expect(sniff(TestJpeg.header(width: 10, height: 10) + [0x50, 0x4B, 0x03, 0x04]) == .jpeg)
    #expect(sniff(ascii("%PDF-1.4\n<html><script>")) == .pdf)
  }

  @Test("should sniff only the first bytes it is given")
  func sniffsOnlyTheBytesGiven() {
    let head = ascii("plain words ") + [0x00]

    #expect(MediaSniffer.sniff(head, length: head.count - 1) == .text)
    #expect(MediaSniffer.sniff(head) == .unknown)
  }

  // MARK: - The inline allowlist

  @Test("should render inline only JPEG and PNG images whose claim matches")
  func rendersOnlyMatchingJpegAndPng() {
    #expect(MediaSniffer.fitsKind(.image, claimedMediaType: "image/jpeg", sniffed: .jpeg))
    #expect(MediaSniffer.fitsKind(.image, claimedMediaType: "image/png", sniffed: .png))

    #expect(!MediaSniffer.fitsKind(.image, claimedMediaType: "image/png", sniffed: .jpeg))
    #expect(!MediaSniffer.fitsKind(.image, claimedMediaType: "image/jpeg", sniffed: .png))
  }

  @Test("should render an animated type inline only as the format it names")
  func rendersAnimatedTypesAsTheirFormat() {
    let table: [(claim: String, sniffed: SniffedType, fits: Bool)] = [
      ("image/gif", .gif, true), ("image/webp", .webp, true), ("image/apng", .png, true),
      ("image/gif", .webp, false), ("image/webp", .gif, false), ("image/apng", .jpeg, false),
      ("image/gif", .png, false), ("image/png", .gif, false),
    ]
    for row in table {
      #expect(
        MediaSniffer.fitsKind(.image, claimedMediaType: row.claim, sniffed: row.sniffed)
          == row.fits, "\(row.claim) \(row.sniffed)")
    }
  }

  @Test("should refuse HEIF and AVIF as images")
  func refusesHeifAndAvifAsImages() {
    for type in [SniffedType.heif, .avif] {
      #expect(
        !MediaSniffer.fitsKind(.image, claimedMediaType: "image/jpeg", sniffed: type), "\(type)")
      #expect(
        !MediaSniffer.fitsKind(.image, claimedMediaType: type.mediaType, sniffed: type), "\(type)")
    }
  }

  @Test("should refuse SVG and HTML as images whatever they claim")
  func refusesSvgAndHtmlAsImages() {
    let svg = sniff(ascii("<svg onload=\"alert(1)\">"))
    let html = sniff(ascii("<html><img src=x onerror=alert(1)>"))

    for claim in ["image/jpeg", "image/png", "image/svg+xml"] {
      #expect(!MediaSniffer.fitsKind(.image, claimedMediaType: claim, sniffed: svg))
      #expect(!MediaSniffer.fitsKind(.image, claimedMediaType: claim, sniffed: html))
    }
  }

  @Test("should accept MP4 video and voice and keep audio-only MP4 out of video")
  func acceptsMp4VideoAndVoice() {
    #expect(MediaSniffer.fitsKind(.video, claimedMediaType: "video/mp4", sniffed: .mp4))
    #expect(MediaSniffer.fitsKind(.voice, claimedMediaType: "audio/mp4", sniffed: .mp4))
    #expect(MediaSniffer.fitsKind(.voice, claimedMediaType: "audio/mp4", sniffed: .m4a))

    #expect(!MediaSniffer.fitsKind(.video, claimedMediaType: "video/mp4", sniffed: .m4a))
    #expect(!MediaSniffer.fitsKind(.video, claimedMediaType: "video/mp4", sniffed: .heif))
    #expect(!MediaSniffer.fitsKind(.video, claimedMediaType: "video/mp4", sniffed: .quicktime))
    #expect(!MediaSniffer.fitsKind(.video, claimedMediaType: "audio/mp4", sniffed: .mp4))
    #expect(!MediaSniffer.fitsKind(.voice, claimedMediaType: "audio/mp4", sniffed: .jpeg))
  }

  @Test("should leave a file a file and report whether its claim matches")
  func leavesAFileAFile() {
    #expect(MediaSniffer.fitsKind(.file, claimedMediaType: "application/pdf", sniffed: .zip))

    #expect(MediaSniffer.matchesClaim("application/pdf", sniffed: .pdf))
    #expect(MediaSniffer.matchesClaim("text/plain", sniffed: .text))
    #expect(!MediaSniffer.matchesClaim("application/pdf", sniffed: .zip))
    #expect(!MediaSniffer.matchesClaim("text/plain", sniffed: .html))
    #expect(!MediaSniffer.matchesClaim("application/octet-stream", sniffed: .unknown))
  }

  @Test("should confirm an honest office document's claim")
  func confirmsAnHonestOfficeClaim() {
    let word = sniff(zipped("[Content_Types].xml", "_rels/.rels", "word/document.xml"))
    let odt = sniff(odf(Self.odtType))

    #expect(MediaSniffer.matchesClaim(Self.docxType, sniffed: word))
    #expect(MediaSniffer.matchesClaim(Self.odtType, sniffed: odt))
    #expect(MediaSniffer.matchesClaim(Self.xlsxType, sniffed: .xlsx))
    #expect(MediaSniffer.matchesClaim(Self.pptxType, sniffed: .pptx))
    #expect(MediaSniffer.matchesClaim("application/epub+zip", sniffed: .epub))
  }

  @Test("should confirm an office claim only for its own type")
  func confirmsAnOfficeClaimOnlyForItsOwnType() {
    let docm = "application/vnd.ms-word.document.macroEnabled.12"
    let dotx = "application/vnd.openxmlformats-officedocument.wordprocessingml.template"

    for claim in [Self.xlsxType, Self.pptxType, docm, dotx, Self.odtType, "application/zip"] {
      #expect(!MediaSniffer.matchesClaim(claim, sniffed: .docx), "\(claim)")
    }
    for claim in [Self.docxType, Self.xlsxType, Self.pptxType] {
      #expect(MediaSniffer.matchesClaim(claim, sniffed: .ooxml), "\(claim)")
    }
    for claim in [docm, dotx, Self.odtType, "application/zip", SniffedType.ooxml.mediaType] {
      #expect(!MediaSniffer.matchesClaim(claim, sniffed: .ooxml), "\(claim)")
    }
    for claim in [
      Self.docxType, "application/vnd.oasis.opendocument.spreadsheet", "application/zip",
    ] {
      #expect(!MediaSniffer.matchesClaim(claim, sniffed: .odt), "\(claim)")
    }
  }

  @Test("should not confirm an office claim for a plain ZIP, an ODF document or an app")
  func doesNotConfirmOfficeForZipOdfOrApp() {
    let plain = sniff(zipped("photos/beach.jpg", "notes.txt"))
    let odt = sniff(odf(Self.odtType))
    let apk = sniff(zipped("[Content_Types].xml", "AndroidManifest.xml", "classes.dex"))

    for type in [plain, odt, apk] {
      #expect(!MediaSniffer.matchesClaim(Self.docxType, sniffed: type), "\(type)")
    }
    #expect(MediaSniffer.matchesClaim("application/zip", sniffed: plain))
    #expect(!MediaSniffer.matchesClaim("application/zip", sniffed: apk))
    #expect(MediaSniffer.matchesClaim("application/vnd.android.package-archive", sniffed: apk))
  }

  @Test("should confirm HEIC for HEIF bytes and audio for an MP4 brand")
  func confirmsHeicForHeifAndAudioForMp4() {
    #expect(MediaSniffer.matchesClaim("image/heic", sniffed: sniff(ftyp("heic"))))
    #expect(MediaSniffer.matchesClaim("image/heic", sniffed: sniff(ftyp("mif1"))))
    #expect(MediaSniffer.matchesClaim("image/heif", sniffed: .heif))
    #expect(!MediaSniffer.matchesClaim("image/jpeg", sniffed: .heif))

    #expect(MediaSniffer.matchesClaim("audio/mp4", sniffed: sniff(ftyp("mp42"))))
    #expect(MediaSniffer.matchesClaim("audio/mp4", sniffed: sniff(ftyp("isom"))))
    #expect(MediaSniffer.matchesClaim("video/mp4", sniffed: .mp4))
    #expect(!MediaSniffer.matchesClaim("video/mp4", sniffed: .m4a))
    #expect(!MediaSniffer.matchesClaim("audio/mp4", sniffed: .quicktime))
  }

  // MARK: - Not in MediaSnifferTest: what the port itself states

  @Test("reads the frame size through NyxProtocol's JpegFrame")
  func readsTheJpegFrameThroughNyxProtocol() {
    let header = TestJpeg.header(width: 128, height: 96)

    #expect(MediaSniffer.jpegFrame(header) == JpegFrame(width: 128, height: 96, isBaseline: true))
    #expect(MediaSniffer.jpegFrame(ascii("<svg>")) == nil)
  }

  @Test("reads at most the head size, whatever length it is given")
  func readsAtMostTheHeadSize() {
    // Text up to the head, then a byte that would make it binary
    let head = [UInt8](repeating: UInt8(ascii: "a"), count: MediaSniffer.headSize) + [0x00]

    #expect(MediaSniffer.sniff(head) == .text)
    #expect(MediaSniffer.sniff(head, length: head.count) == .text)
    #expect(MediaSniffer.sniff(head, length: 0) == .unknown)
    #expect(MediaSniffer.sniff(head, length: -1) == .unknown)
  }

  @Test("finds an XML document's svg root as ART's ICU regex does, NEL and NBSP included")
  func findsTheSvgRootAsIcuDoes() {
    // ICU's \s is Unicode's White_Space: in ISO 8859-1 also VT, NEL (0x85) and NBSP (0xA0)
    for end: UInt8 in [0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0x85, 0xA0, 0x3E, 0x2F] {
      #expect(sniff(ascii("<?xml?><svg") + [end]) == .svg, "\(end)")
    }
    for end: UInt8 in [0x1C, 0x2D, 0x41] {
      #expect(sniff(ascii("<?xml?><svg") + [end]) == .xml, "\(end)")
    }
    // At the start, a tag ends only at a space, '>', a tab, a line feed, a carriage return or '/'
    #expect(sniff(ascii("<svg") + [0x0C]) == .text)
    #expect(sniff(ascii("<svg") + [0xA0]) == .text)
  }

  @Test("matches tags in ASCII case only, as Android's upper-cased ISO 8859-1 text does")
  func matchesTagsInAsciiCaseOnly() {
    #expect(sniff(ascii("<SvG>")) == .svg)
    #expect(sniff(ascii("<?XmL?><sVg/>")) == .svg)
    // ß upper-cases to "SS", which neither starts nor ends a tag
    #expect(sniff(ascii("<?xml?><ßvg>")) == .xml)
    #expect(sniff(ascii("<scripß>")) == .text)
    #expect(sniff(ascii("<!-ß>")) == .text)
    // A letter beyond ASCII never matches an ASCII one
    #expect(sniff(ascii("<htmÌ>")) == .text)
  }

  @Test("calls a cut-off ftyp brand unknown and stops there")
  func callsACutOffBrandUnknown() {
    // ftyp at offset 4 decides, even without the brand: these heads are text otherwise
    #expect(sniff(ascii("abcdftyp")) == .unknown)
    #expect(sniff(ascii("abcdftypis")) == .unknown)
    #expect(sniff(ascii("abcdftyq")) == .text)
  }

  // MARK: - Helpers

  private func sniff(_ head: [UInt8]) -> SniffedType { MediaSniffer.sniff(head) }

  private func ftyp(_ brand: String) -> [UInt8] {
    [0, 0, 0, 0x18] + ascii("ftyp") + ascii(brand) + [0, 0, 2, 0] + ascii(brand) + ascii("mp41")
  }

  private func ascii(_ text: String) -> [UInt8] { TestZip.ascii(text) }

  private func zeros(_ count: Int) -> [UInt8] { [UInt8](repeating: 0, count: count) }

  private func entry(
    _ name: String,
    _ data: [UInt8],
    method: Int = TestZip.deflated,
    extra: [UInt8] = [],
    compressedSize: Int64? = nil
  ) -> [UInt8] {
    TestZip.entry(name, data, method: method, extra: extra, compressedSize: compressedSize)
  }

  private func deflated(_ size: Int) -> [UInt8] { TestZip.deflatedData(size) }

  /// An archive as `java.util.zip` writes it: deflated entries, with their sizes in data
  /// descriptors.
  private func zipped(_ names: String...) -> [UInt8] {
    zip(names.map { ($0, ascii("<?xml version=\"1.0\"?><part name=\"\($0)\"/>")) }, stored: [])
  }

  /// An ODF document whose first entry `mimetype` holds `mimetype`, stored unless `stored` is
  /// false.
  private func odf(_ mimetype: String, stored: Bool = true) -> [UInt8] {
    let entries = [
      ("mimetype", ascii(mimetype)),
      ("content.xml", ascii("<office:document-content/>")),
      ("META-INF/manifest.xml", ascii("<manifest:manifest/>")),
    ]
    return zip(entries, stored: stored ? ["mimetype"] : [])
  }

  /// `entries` as `ZipOutputStream` lays them out: each local header (UTF-8 names, flag 0x0800),
  /// its data, for a deflated entry flag 0x0808, zero sizes and a data descriptor after the data,
  /// then the central directory and its end record.
  private func zip(_ entries: [(String, [UInt8])], stored: Set<String>) -> [UInt8] {
    var out: [UInt8] = []
    var central: [UInt8] = []
    for (name, data) in entries {
      let isStored = stored.contains(name)
      let body = isStored ? data : TestDeflate.raw(data)
      let crc = Int(TestDeflate.crc32(data))
      let version = isStored ? 10 : 20
      let flags = isStored ? 0x0800 : 0x0808
      let method = isStored ? TestZip.stored : TestZip.deflated
      let nameBytes = ascii(name)
      let offset = out.count
      let sizes: [UInt8] = le32(crc) + le32(body.count) + le32(data.count)
      // The local header: the CRC and sizes here when stored, in a data descriptor when deflated
      out += TestZip.localSignature
      out += le16(version) + le16(flags) + le16(method) + le32(0)
      out += isStored ? sizes : TestMp4.zeros(12)
      out += le16(nameBytes.count) + le16(0)
      out += nameBytes
      out += body
      if !isStored {
        out += [0x50, 0x4B, 0x07, 0x08]
        out += sizes
      }
      central += [0x50, 0x4B, 0x01, 0x02]
      central += le16(version) + le16(version) + le16(flags) + le16(method)
      central += le32(0)
      central += sizes
      central += le16(nameBytes.count) + le16(0) + le16(0) + le16(0)
      central += le16(0) + le32(0) + le32(offset)
      central += nameBytes
    }
    var end: [UInt8] = [0x50, 0x4B, 0x05, 0x06]
    end += le16(0) + le16(0) + le16(entries.count) + le16(entries.count)
    end += le32(central.count) + le32(out.count) + le16(0)
    return out + central + end
  }

  private func le16(_ value: Int) -> [UInt8] { TestZip.littleEndian16(value) }

  private func le32(_ value: Int) -> [UInt8] { TestZip.littleEndian32(value) }
}
