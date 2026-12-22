import Foundation

/// What nyx-android's test `data/attachments/crypto/SniffFixtureGenerator.kt` writes as
/// `sniff_fixture.json`, the ZIP container vectors of nyx-android's
/// `docs/protocols/attachments.md`, "On the device": its cases, its rules and its `generate()`,
/// with Gson's pretty printing written out in `GsonText`.
///
/// `SniffFixtureTests` checks that the committed fixture is exactly this text, so the port of
/// `TestZip` writes every head byte for byte as Android's does. The fixture is nyx-android's and
/// is copied from there, never written from here: the generator's own test, which writes the file
/// when `NYX_SNIFF_FIXTURE_OUT` names it, is not ported.
///
/// Every expected media type is written out here by hand, never asked of `MediaSniffer`.
enum SniffFixtureGenerator {
  /// One vector: `head` sniffs as `expected`, by the §6.12 rule named `rule`.
  struct Case {
    let name: String
    let rule: String
    let head: [UInt8]
    let expected: String

    init(_ name: String, _ rule: String, _ head: [UInt8], _ expected: String) {
      self.name = name
      self.rule = rule
      self.head = head
      self.expected = expected
    }
  }

  /// How many bytes of the head a sniffer reads (§6.12, "the first 4 KiB").
  static let headSize = 4_096

  private static let odt = "application/vnd.oasis.opendocument.text"
  private static let ods = "application/vnd.oasis.opendocument.spreadsheet"
  private static let odp = "application/vnd.oasis.opendocument.presentation"
  private static let odg = "application/vnd.oasis.opendocument.graphics"
  private static let epub = "application/epub+zip"
  private static let apk = "application/vnd.android.package-archive"
  private static let jar = "application/java-archive"
  private static let docx =
    "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
  private static let xlsx = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
  private static let pptx =
    "application/vnd.openxmlformats-officedocument.presentationml.presentation"
  private static let ooxml = "application/vnd.openxmlformats-officedocument"
  private static let zip = "application/zip"

  private static let ruleApp = "app"
  private static let ruleMimetype = "mimetype"
  private static let ruleJava = "java"
  private static let ruleOpc = "opc"
  private static let ruleZip = "zip"
  private static let ruleHead = "head"

  /// The §6.12 rules, in the order they decide.
  static let rules: [(name: String, text: String)] = [
    (
      ruleApp,
      "An entry named AndroidManifest.xml or classes*.dex (classes.dex, classes2.dex and so on) at the root makes it \(apk), whatever else is there."
    ),
    (
      ruleMimetype,
      "Otherwise a first entry named mimetype decides alone. Stored (method 0), with content exactly \(odt), \(ods), \(odp), \(odg) or \(epub), it is that type; deflated, holding anything else, or cut off by the head, it is \(zip). Its META-INF/ and OPC entries count for nothing."
    ),
    (ruleJava, "Otherwise an entry under META-INF/ makes it \(jar)."),
    (
      ruleOpc,
      "Failing that, an OPC entry ([Content_Types].xml, or a name under _rels/, docProps/ or customXml/) makes it an OOXML document: \(docx), \(xlsx) or \(pptx) when exactly one of the part folders word/, xl/ and ppt/ appears, and \(ooxml) when none does."
    ),
    (
      ruleZip,
      "Anything else is \(zip): an archive whose part folders disagree, names that only resemble an app's, and a head that starts with an end-of-central-directory record."
    ),
    (
      ruleHead,
      "Only the local file headers in the first head_size bytes count. The walk follows each entry's compressed size, scans for the next local header signature when the size is in a data descriptor (general-purpose bit 3) or is 0xFFFFFFFF (ZIP64), and stops at a header that does not fit the head."
    ),
  ]

  /// A 9-byte extended-timestamp extra field.
  private static let timestampExtra: [UInt8] = [
    0x55, 0x54, 0x05, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00,
  ]

  /// Stand-in data of every entry but the filler below: nothing reads it.
  private static func part() -> [UInt8] { TestZip.deflatedData(32) }

  /// A stored entry that fills the head, so whatever follows it lies past the head.
  private static let headFiller = [UInt8](repeating: 0, count: headSize)

  private static let stored = TestZip.stored
  private static let deflated = TestZip.deflated

  static let cases: [Case] = [
    Case("odt", ruleMimetype, odf(odt), odt),
    Case("ods", ruleMimetype, odf(ods), ods),
    Case("odp", ruleMimetype, odf(odp), odp),
    Case("odg", ruleMimetype, odf(odg), odg),
    Case(
      "epub", ruleMimetype,
      entry("mimetype", ascii(epub), stored) + entry("META-INF/container.xml", part())
        + entry("OEBPS/content.opf", part()),
      epub),
    Case(
      "odt_mimetype_after_extra_field", ruleMimetype,
      entry("mimetype", ascii(odt), stored, extra: timestampExtra) + entry("content.xml", part()),
      odt),
    Case(
      "odt_with_opc_entries", ruleMimetype,
      entry("mimetype", ascii(odt), stored) + entry("[Content_Types].xml", part())
        + entry("META-INF/manifest.xml", part()),
      odt),
    Case("mimetype_unknown_type", ruleMimetype, odf("application/x-krita"), zip),
    Case(
      "mimetype_odf_template", ruleMimetype,
      odf("application/vnd.oasis.opendocument.text-template"), zip),
    Case("mimetype_trailing_newline", ruleMimetype, odf("\(odt)\n"), zip),
    Case("mimetype_deflated", ruleMimetype, odf(odt, method: deflated), zip),
    Case(
      "mimetype_cut_off", ruleMimetype,
      Array(odf(odt).prefix(30 + "mimetype".count + odt.count - 1)), zip),
    Case(
      "mimetype_then_java_entries",
      ruleMimetype,
      entry("mimetype", ascii(jar), stored) + entry("META-INF/MANIFEST.MF", part())
        + entry("com/nyx/Main.class", part()),
      zip
    ),
    Case(
      "mimetype_then_opc_entries",
      ruleMimetype,
      entry("mimetype", ascii("application/x-krita"), stored) + entry("[Content_Types].xml", part())
        + entry("word/document.xml", part()),
      zip
    ),
    Case(
      "apk", ruleApp,
      entry("AndroidManifest.xml", part()) + entry("classes.dex", part())
        + entry("resources.arsc", part(), stored),
      apk),
    Case(
      "apk_signature_first",
      ruleApp,
      entry("META-INF/MANIFEST.MF", part()) + entry("META-INF/CERT.RSA", part())
        + entry("AndroidManifest.xml", part()),
      apk
    ),
    Case(
      "apk_second_dex_only", ruleApp,
      entry("res/layout/main.xml", part()) + entry("classes2.dex", part()), apk),
    Case(
      "apk_with_opc_entries",
      ruleApp,
      entry("[Content_Types].xml", part()) + entry("AndroidManifest.xml", part())
        + entry("word/document.xml", part()),
      apk
    ),
    Case(
      "apk_behind_deflated_mimetype",
      ruleApp,
      entry("mimetype", ascii(odt), deflated) + entry("AndroidManifest.xml", part())
        + entry("classes.dex", part()),
      apk
    ),
    Case(
      "apk_behind_unknown_mimetype",
      ruleApp,
      entry("mimetype", ascii("application/x-krita"), stored)
        + entry("META-INF/MANIFEST.MF", part())
        + entry("classes.dex", part()),
      apk
    ),
    Case(
      "apk_behind_odt_mimetype",
      ruleApp,
      entry("mimetype", ascii(odt), stored) + entry("content.xml", part())
        + entry("AndroidManifest.xml", part()),
      apk
    ),
    Case(
      "jar", ruleJava, entry("META-INF/MANIFEST.MF", part()) + entry("com/nyx/Main.class", part()),
      jar),
    Case(
      "jar_with_opc_entries",
      ruleJava,
      entry("[Content_Types].xml", part()) + entry("META-INF/MANIFEST.MF", part())
        + entry("xl/workbook.xml", part()),
      jar
    ),
    Case(
      "docx", ruleOpc,
      entry("[Content_Types].xml", part()) + entry("_rels/.rels", part())
        + entry("word/document.xml", part()),
      docx),
    Case(
      "xlsx_docprops_first",
      ruleOpc,
      entry("docProps/app.xml", part()) + entry("docProps/core.xml", part())
        + entry("xl/workbook.xml", part()) + entry("[Content_Types].xml", part()),
      xlsx
    ),
    Case(
      "pptx", ruleOpc,
      entry("[Content_Types].xml", part()) + entry("_rels/.rels", part())
        + entry("ppt/presentation.xml", part()),
      pptx),
    Case(
      "ooxml_custom_xml_only", ruleOpc,
      entry("customXml/item1.xml", part()) + entry("media/image1.png", part(), stored), ooxml),
    Case(
      "docx_rels_first_data_descriptors",
      ruleHead,
      ["_rels/.rels", "docProps/core.xml", "word/document.xml", "[Content_Types].xml"].reduce([]) {
        head, name in head + entry(name, part(), flags: TestZip.dataDescriptor)
      },
      docx
    ),
    Case(
      "docx_zip64_size", ruleHead,
      entry("[Content_Types].xml", part(), compressedSize: 0xFFFF_FFFF)
        + entry("word/document.xml", part()),
      docx),
    Case(
      "ooxml_part_past_head",
      ruleHead,
      entry("[Content_Types].xml", part()) + entry("docProps/thumbnail.jpeg", headFiller, stored)
        + entry("word/document.xml", part()),
      ooxml
    ),
    Case(
      "apk_entries_past_head_behind_opc",
      ruleHead,
      entry("[Content_Types].xml", part()) + entry("assets/padding.bin", headFiller, stored)
        + entry("AndroidManifest.xml", part()) + entry("classes.dex", part()),
      ooxml
    ),
    Case(
      "apk_entries_past_head_behind_mimetype",
      ruleHead,
      entry("mimetype", ascii(odt), stored) + entry("assets/padding.bin", headFiller, stored)
        + entry("classes.dex", part()),
      odt
    ),
    Case(
      "name_longer_than_head", ruleHead,
      withFirstNameLength(entry("[Content_Types].xml", part()), 0xFFFF), zip),
    Case(
      "opc_part_folders_disagree",
      ruleZip,
      entry("[Content_Types].xml", part()) + entry("word/document.xml", part())
        + entry("xl/workbook.xml", part()),
      zip
    ),
    Case(
      "plain_archive", ruleZip, entry("photos/beach.jpg", part()) + entry("notes.txt", part()),
      zip),
    Case(
      "word_folder_without_opc", ruleZip,
      entry("word/notes.txt", part()) + entry("word/draft.txt", part()), zip),
    Case(
      "app_lookalike_names",
      ruleZip,
      entry("classesX.dex", part()) + entry("assets/classes.dex", part())
        + entry("AndroidManifest.xml.bak", part()),
      zip
    ),
    Case(
      "end_of_central_directory", ruleZip,
      [0x50, 0x4B, 0x05, 0x06] + [UInt8](repeating: 0, count: 18), zip),
  ]

  /// The fixture's text, as Gson's pretty printer writes it, with a final line feed.
  static func generate() -> String {
    let root: GsonText.Value = .object([
      ("spec", .string("nyx-android attachments.md §6.12, ZIP containers")),
      (
        "generator",
        .string(
          "nyx-android app/src/test/java/com/nyx/nyxchat/data/attachments/crypto/SniffFixtureGenerator.kt"
        )
      ),
      ("head_size", .number(headSize)),
      ("notes", .array(notes().map(GsonText.Value.string))),
      ("rules", .object(rules.map { ($0.name, .string($0.text)) })),
      (
        "cases",
        .array(
          cases.map { testCase in
            .object([
              ("name", .string(testCase.name)),
              ("rule", .string(testCase.rule)),
              ("head_hex", .string(NyxBlobReference.hex(Data(testCase.head)))),
              ("expected_media_type", .string(testCase.expected)),
            ])
          })
      ),
    ])
    return GsonText.pretty(root) + "\n"
  }

  private static func notes() -> [String] {
    [
      "Each case is the start of a decrypted attachment, head_hex, and the media type a sniffer must give it, expected_media_type. rule names the rule that decides the case (see rules, which apply in the order listed).",
      "A sniffer reads at most the first head_size bytes and inflates nothing. A head_hex longer than head_size holds entries past the head, which must not count.",
      "Entry data is stand-in bytes and every CRC-32 is zero, so a sniffer that inflates or checks a CRC fails these cases.",
      "\(ooxml) is an OPC package whose head names no word/, xl/ or ppt/ part. It is the prefix the three OOXML document types share, not a registered type.",
    ]
  }

  /// `head` with the name length of its first local header set to `length`.
  private static func withFirstNameLength(_ head: [UInt8], _ length: Int) -> [UInt8] {
    var copy = head
    copy[26] = UInt8(truncatingIfNeeded: length)
    copy[27] = UInt8(truncatingIfNeeded: length >> 8)
    return copy
  }

  /// An ODF-style archive: a first entry `mimetype` holding `mimetype`, then content and a
  /// manifest.
  private static func odf(_ mimetype: String, method: Int = TestZip.stored) -> [UInt8] {
    entry("mimetype", ascii(mimetype), method) + entry("content.xml", part())
      + entry("META-INF/manifest.xml", part())
  }

  private static func entry(
    _ name: String,
    _ data: [UInt8],
    _ method: Int = TestZip.deflated,
    flags: Int = 0,
    extra: [UInt8] = [],
    compressedSize: Int64? = nil
  ) -> [UInt8] {
    TestZip.entry(
      name, data, method: method, flags: flags, extra: extra, compressedSize: compressedSize)
  }

  private static func ascii(_ text: String) -> [UInt8] { TestZip.ascii(text) }
}

/// The text Gson's `GsonBuilder().setPrettyPrinting().disableHtmlEscaping()` writes: two spaces of
/// indent, `"name": value`, each member and element on a line of its own, and its string escapes.
enum GsonText {
  indirect enum Value {
    case string(String)
    case number(Int)
    case array([Value])
    case object([(String, Value)])
  }

  static func pretty(_ value: Value) -> String {
    var out = ""
    write(value, indent: 0, into: &out)
    return out
  }

  private static func write(_ value: Value, indent: Int, into out: inout String) {
    switch value {
    case .string(let text):
      out += quoted(text)
    case .number(let number):
      out += String(number)
    case .array(let elements):
      guard !elements.isEmpty else {
        out += "[]"
        return
      }
      out += "["
      for (index, element) in elements.enumerated() {
        out += (index == 0 ? "\n" : ",\n") + spaces(indent + 1)
        write(element, indent: indent + 1, into: &out)
      }
      out += "\n" + spaces(indent) + "]"
    case .object(let members):
      guard !members.isEmpty else {
        out += "{}"
        return
      }
      out += "{"
      for (index, (name, member)) in members.enumerated() {
        out += (index == 0 ? "\n" : ",\n") + spaces(indent + 1) + quoted(name) + ": "
        write(member, indent: indent + 1, into: &out)
      }
      out += "\n" + spaces(indent) + "}"
    }
  }

  private static func spaces(_ level: Int) -> String {
    String(repeating: "  ", count: level)
  }

  /// Gson's `JsonWriter` escapes without HTML escaping: `"` and `\`, the C0 controls (`\t`, `\b`,
  /// `\n`, `\r` and `\f` by name, the rest as `\u00XX`), and U+2028 and U+2029.
  private static func quoted(_ text: String) -> String {
    var out = "\""
    for scalar in text.unicodeScalars {
      switch scalar {
      case "\"": out += "\\\""
      case "\\": out += "\\\\"
      case "\t": out += "\\t"
      case "\u{08}": out += "\\b"
      case "\n": out += "\\n"
      case "\r": out += "\\r"
      case "\u{0C}": out += "\\f"
      case "\u{2028}", "\u{2029}": out += String(format: "\\u%04x", scalar.value)
      case _ where scalar.value < 0x20: out += String(format: "\\u%04x", scalar.value)
      default: out.unicodeScalars.append(scalar)
      }
    }
    return out + "\""
  }
}
