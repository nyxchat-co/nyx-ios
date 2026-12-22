import NyxFoundation

/// The `link_preview` object a message body carries next to its text (`docs/protocols/whistles.md`,
/// "Messages, receipts and the ratchet"): `{"url": "https://…", "title": "…", "description": "…"?,
/// "thumb": "<base64 JPEG>"?}`. No `site` is sent; a receiver derives the host from `url`.
///
/// The same codec reads the object off the wire, with the receiver's rules (`decode(_:text:isWhistle:)`),
/// and keeps a preview in the database, where the thumbnail lives in a table of its own
/// (`encodeStored(_:)`, `decodeStored(_:)`).
public enum LinkPreviewCodec {
  /// Longest title, in code points. A longer one is cut.
  public static let maxTitleCodePoints = 200

  /// Longest description, in code points. A longer one is cut.
  public static let maxDescriptionCodePoints = 300

  /// Largest thumbnail, in bytes of JPEG.
  public static let maxThumbBytes = 32_768

  /// Longest `url`, in UTF-16 units; a longer one is neither previewed nor accepted.
  public static let maxURLLength = 2_048

  /// The member of a body that holds a link preview.
  public static let fieldLinkPreview = "link_preview"
  private static let fieldURL = "url"
  private static let fieldTitle = "title"
  private static let fieldDescription = "description"
  private static let fieldThumb = "thumb"
  private static let fieldHasThumb = "has_thumb"

  /// `https://`.
  private static let httpsPrefix = Array("https://".utf16)

  /// Base64 of `maxThumbBytes` bytes, padded, with a little slack so an exact fit is never refused.
  private static let maxThumbBase64Length = (maxThumbBytes + 2) / 3 * 4

  /// Whether `url` is one a preview may name: https with something after the scheme, and not over
  /// `maxURLLength`. The scheme is matched as Kotlin's `startsWith(ignoreCase = true)` does, so
  /// `ſ` (U+017F), which uppercases to `S`, reads as an `s`.
  public static func isPreviewableUrl(_ url: String) -> Bool {
    let units = Array(url.utf16)
    guard units.count >= httpsPrefix.count + 1, units.count <= maxURLLength else { return false }
    guard JavaText.equalsIgnoringCase(units[0..<httpsPrefix.count], "https://") else {
      return false
    }
    return hasPlainAuthority(units)
  }

  /// Whether the address names its host plainly: no backslash anywhere (a browser reads `\` as
  /// `/`, so `https://evil.com\@bank.com` goes to evil.com) and no user info before an `@` in the
  /// authority, which ends at the first `/`, `?` or `#`.
  private static func hasPlainAuthority(_ url: [UInt16]) -> Bool {
    if url.contains(0x5C) { return false }
    let from = httpsPrefix.count
    let authorityEnd =
      url[from...].firstIndex { $0 == 0x2F || $0 == 0x3F || $0 == 0x23 } ?? url.count
    guard let at = url[from...].firstIndex(of: 0x40) else { return true }
    return at >= authorityEnd
  }

  /// `text` without what could make it read differently from what it is: control characters become
  /// a space and every format character (bidi controls, zero-width characters, the byte order
  /// mark) goes. The title and description of a preview are peer-written words.
  private static func cleaned(_ text: String) -> String {
    var out = String.UnicodeScalarView()
    for scalar in text.unicodeScalars {
      if isISOControl(scalar) {
        out.append(" ")
      } else if scalar.properties.generalCategory == .format {
        continue
      } else {
        out.append(scalar)
      }
    }
    return String(out)
  }

  /// `Character.isISOControl(cp)`: U+0000 to U+001F and U+007F to U+009F.
  private static func isISOControl(_ scalar: Unicode.Scalar) -> Bool {
    scalar.value <= 0x1F || (0x7F...0x9F).contains(scalar.value)
  }

  /// Whether `bytes` open like a JPEG: the start-of-image marker and the one that follows it.
  public static func looksLikeJpeg(_ bytes: [UInt8]) -> Bool {
    bytes.count > 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF
  }

  /// `preview` as its wire object: U+0000 removed from every string, the title and description cut
  /// to their limits, and a thumbnail over `maxThumbBytes` or not a JPEG left out.
  public static func toJSON(_ preview: LinkPreview) -> JSONObject {
    toJSON(preview, withThumb: true)
  }

  private static func toJSON(_ preview: LinkPreview, withThumb: Bool) -> JSONObject {
    var json = JSONObject()
    json.put(fieldURL, WireLimits.withoutNul(preview.url))
    json.put(fieldTitle, cut(WireLimits.withoutNul(preview.title), maxTitleCodePoints))
    if let description = preview.pageDescription {
      let cutDescription = cut(WireLimits.withoutNul(description), maxDescriptionCodePoints)
      if !cutDescription.isEmpty { json.put(fieldDescription, cutDescription) }
    }
    if withThumb, let thumb = preview.thumb, thumb.count <= maxThumbBytes, looksLikeJpeg(thumb) {
      json.put(fieldThumb, JavaBase64.encode(thumb))
    }
    return json
  }

  /// The preview `json` holds for a message with `text`, or nil when the receiver drops it (the
  /// text stays): the conversation is a whistle, `url` is not https or does not occur verbatim in
  /// `text`, the title is blank, or the thumbnail is over `maxThumbBytes` or is not a JPEG. An
  /// over-long title or description is cut.
  public static func decode(_ json: JSONObject, text: String, isWhistle: Bool) -> LinkPreview? {
    if isWhistle { return nil }
    guard let url = json.opt(fieldURL)?.stringValue.map(WireLimits.withoutNul) else { return nil }
    guard isPreviewableUrl(url), containsCodeUnits(text, url) else { return nil }
    guard
      let rawTitle = json.opt(fieldTitle)?.stringValue.map(WireLimits.withoutNul).map(cleaned),
      case let title = cut(rawTitle, maxTitleCodePoints), !JavaText.isKotlinBlank(title)
    else { return nil }
    var description = json.opt(fieldDescription)?.stringValue.map(WireLimits.withoutNul)
      .map(cleaned).map { cut($0, maxDescriptionCodePoints) }
    if let candidate = description, JavaText.isKotlinBlank(candidate) { description = nil }
    var thumb: [UInt8]?
    switch json.opt(fieldThumb) {
    case nil, .null:
      thumb = nil
    case .string(let encoded):
      guard let bytes = thumbOf(encoded) else { return nil }
      thumb = bytes
    default:
      return nil
    }
    return LinkPreview(url: url, title: title, pageDescription: description, thumb: thumb)
  }

  /// The url, title and description of `preview` as the JSON the database keeps, and whether it has
  /// a thumbnail; the thumbnail has a table of its own. Nil only where org.json cannot write the
  /// text back, which strings never are.
  public static func encodeStored(_ preview: LinkPreview) -> String? {
    var json = toJSON(preview, withThumb: false)
    if preview.hasThumb { json.put(fieldHasThumb, true) }
    return json.serialized()
  }

  /// The preview a row keeps: `stored`, with no thumbnail bytes, or nil when `stored` is missing or
  /// unreadable.
  public static func decodeStored(_ stored: String?) -> LinkPreview? {
    guard let stored, !JavaText.isKotlinBlank(stored) else { return nil }
    guard let json = try? JSONObject(parsing: stored) else { return nil }
    guard let url = json.opt(fieldURL)?.stringValue, let title = json.opt(fieldTitle)?.stringValue
    else { return nil }
    guard isPreviewableUrl(url), !JavaText.isKotlinBlank(title) else { return nil }
    return LinkPreview(
      url: url,
      title: cut(title, maxTitleCodePoints),
      pageDescription: json.opt(fieldDescription)?.stringValue.map {
        cut($0, maxDescriptionCodePoints)
      },
      hasThumb: json.optBoolean(fieldHasThumb, fallback: false))
  }

  /// The bytes of a base64 thumbnail, or nil when it is not base64, is over the limit or does not
  /// open like a JPEG.
  private static func thumbOf(_ encoded: String) -> [UInt8]? {
    // Measured before decoding, so a huge string costs no allocation
    guard encoded.utf16.count <= maxThumbBase64Length else { return nil }
    guard let bytes = JavaBase64.decode(encoded) else { return nil }
    return bytes.count <= maxThumbBytes && looksLikeJpeg(bytes) ? bytes : nil
  }

  /// `text.contains(needle)` as Kotlin's `String.contains` has it: the same code units in a row,
  /// where Swift's `contains` takes canonically equivalent text for the same.
  public static func containsCodeUnits(_ text: String, _ needle: String) -> Bool {
    let needleUnits = Array(needle.utf16)
    if needleUnits.isEmpty { return true }
    return Array(text.utf16).firstRange(of: needleUnits) != nil
  }

  /// `text` cut to `limit` code points without splitting a surrogate pair.
  private static func cut(_ text: String, _ limit: Int) -> String {
    let scalars = text.unicodeScalars
    guard scalars.count > limit else { return text }
    return String(String.UnicodeScalarView(scalars.prefix(limit)))
  }
}
