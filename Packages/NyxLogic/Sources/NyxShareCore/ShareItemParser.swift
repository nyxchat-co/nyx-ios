import Foundation
import UniformTypeIdentifiers

/// What one `NSItemProvider` of a share offers: the types it registers, in its order, and the name
/// it suggests.
public struct ShareProviderInfo: Sendable, Equatable {
  public var types: [UTType]
  public var suggestedName: String?

  public init(types: [UTType], suggestedName: String? = nil) {
    self.types = types
    self.suggestedName = suggestedName
  }
}

/// What the extension does with one provider.
public enum ShareStep: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
  /// Copy the file of `type`, to the photo path or the document path. `suggestedName` is the
  /// provider's, cut at `ShareLimits.maxNameCharacters`.
  case file(provider: Int, type: UTType, route: ShareManifest.Route, suggestedName: String?)
  /// Read the provider's plain text.
  case text(provider: Int)
  /// Read the provider's web link as text.
  case link(provider: Int)

  /// The case only: neither a name nor a type of what was shared may reach a log.
  public var description: String {
    switch self {
    case .file(_, _, let route, _): "file(\(route.rawValue))"
    case .text: "text"
    case .link: "link"
    }
  }

  public var debugDescription: String { description }
}

/// Turns what another app shares into steps for the extension, or refuses it: the iOS form of
/// nyx-android's `ShareIntentParser`, over what each provider registers.
///
/// Threat model
/// - Asset: the app's private files and whatever the composer would send under the user's name.
/// - Threat actor: any app on the device, which controls every provider of a share and needs no
///   permission to start the share sheet.
/// - Attack vector: a share naming a `file://` URL would make the extension (or the app) read a
///   path of the sender's choosing, and a list of thousands of items or a text of megabytes would
///   stall the process.
/// - Severity: HIGH (CWE-73 External Control of File Name or Path; OWASP MASVS-PLATFORM-1).
///
/// Rules: bytes come only from a provider's file representation of a concrete type, never from a
/// URL it names (a provider that registers only `public.file-url` is dropped); at most
/// `ShareLimits.maxItems` files, in provider order; the text parts joined and cut at
/// `ShareLimits.maxTextCharacters`. The type a sender registers only routes an item to the photo
/// path or the document path; the attach pipeline reads the bytes. Nothing here logs a name or a
/// text, and a share with nothing usable in it has no steps.
public enum ShareItemParser {
  /// The steps for `providers`, in their order; empty when nothing is usable.
  ///
  /// - A type that conforms to an image or a movie: a media file of that type, as the photo picker's
  ///   items are read.
  /// - Else a concrete data type (a PDF, audio, an archive) that is no URL: a document. A text
  ///   type only when the provider also registers `public.file-url`, which is how Files hands a
  ///   text file over; a selected text registers a text type alone.
  /// - Else a web link: its text.
  /// - Else a text type: its text.
  /// - Anything else is dropped.
  public static func plan(_ providers: [ShareProviderInfo]) -> [ShareStep] {
    var steps: [ShareStep] = []
    var files = 0
    for (index, provider) in providers.enumerated() {
      guard let step = step(for: provider, at: index) else { continue }
      if case .file = step {
        guard files < ShareLimits.maxItems else { continue }
        files += 1
      }
      steps.append(step)
    }
    return steps
  }

  /// The text of the shared text and links, in provider order: joined by a new line, cut at
  /// `ShareLimits.maxTextCharacters` UTF-16 code units on a character boundary, and nil when it
  /// is blank.
  public static func text(from parts: [String]) -> String? {
    let joined = parts.joined(separator: "\n")
    let cut = cut(joined, toUnits: ShareLimits.maxTextCharacters)
    return cut.allSatisfy(\.isWhitespace) ? nil : cut
  }

  /// The start of the UTF-8 text in the file at `url`, at most `ShareLimits.maxTextBytes` bytes of
  /// it, read without reading the rest: the extension holds a shared text of megabytes no more
  /// than it holds a file. A character the limit cuts in two is dropped. `nil` when the file
  /// cannot be read or what it holds is no UTF-8.
  public static func text(inFileAt url: URL) -> String? {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    guard let data = try? handle.read(upToCount: ShareLimits.maxTextBytes) else { return nil }
    // Only a cut file can end in half a character
    let whole = data.count < ShareLimits.maxTextBytes ? data : withoutCutCharacter(data)
    guard var text = String(data: whole, encoding: .utf8) else { return nil }
    if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
    return text
  }

  /// `data` without the trailing bytes of a UTF-8 sequence that its end cut short.
  private static func withoutCutCharacter(_ data: Data) -> Data {
    var lead = data.count - 1
    var continuations = 0
    while lead >= 0, continuations < 3, data[lead] & 0xC0 == 0x80 {
      lead -= 1
      continuations += 1
    }
    guard lead >= 0 else { return data }
    let length =
      switch data[lead] {
      case 0xF0...: 4
      case 0xE0...: 3
      case 0xC0...: 2
      default: 1
      }
    return length > continuations + 1 ? data.prefix(lead) : data
  }

  /// `name`, cut at `ShareLimits.maxNameCharacters` characters; nil when it is empty.
  public static func displayName(_ name: String?) -> String? {
    guard let name, !name.isEmpty else { return nil }
    return String(name.prefix(ShareLimits.maxNameCharacters))
  }

  private static func step(for provider: ShareProviderInfo, at index: Int) -> ShareStep? {
    let types = provider.types
    let name = displayName(provider.suggestedName)
    if let media = types.first(where: { $0.conforms(to: .image) || $0.conforms(to: .movie) }) {
      return .file(provider: index, type: media, route: .media, suggestedName: name)
    }
    let isFile = types.contains { $0.conforms(to: .fileURL) }
    if let document = types.first(where: {
      $0.conforms(to: .data) && !$0.conforms(to: .url) && (isFile || !$0.conforms(to: .text))
    }) {
      return .file(provider: index, type: document, route: .document, suggestedName: name)
    }
    // A provider that names a file is no link, whatever else it registers
    if !isFile, types.contains(where: { $0.conforms(to: .url) }) {
      return .link(provider: index)
    }
    if types.contains(where: { $0.conforms(to: .text) }) {
      return .text(provider: index)
    }
    return nil
  }

  /// The longest prefix of `text` that holds at most `units` UTF-16 code units and ends between
  /// two characters.
  private static func cut(_ text: String, toUnits units: Int) -> String {
    guard text.utf16.count > units else { return text }
    var count = 0
    var end = text.startIndex
    for index in text.indices {
      let next = text.index(after: index)
      count += text[index..<next].utf16.count
      if count > units { break }
      end = next
    }
    return String(text[..<end])
  }
}
