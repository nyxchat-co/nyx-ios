/// What another app handed to "Share to Nyx", after validation.
///
/// The sender's claimed types decided only which picker path an item takes, never what it is: the
/// attach pipeline reads the bytes. Held in memory until the user picks a conversation. On iOS the
/// sources are `nyx-pick://` ones, copies the app made from the share extension's staged files.
public struct SharedContent: Sendable, Hashable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  /// The sources the sender calls images or videos; they enter the composer as a photo picker
  /// pick does.
  public var media: [String]
  /// Every other source; they enter as a document-picker pick does.
  public var documents: [String]
  /// The shared text, as the first draft of the message, or nil when there was none.
  public var text: String?

  public init(media: [String] = [], documents: [String] = [], text: String? = nil) {
    self.media = media
    self.documents = documents
    self.text = text
  }

  /// Whether there is nothing in it: no item and no text.
  public var isEmpty: Bool {
    media.isEmpty && documents.isEmpty && (text ?? "").isEmpty
  }

  /// Counts only: neither the sources nor the text may reach a log.
  public var description: String {
    "SharedContent(media=\(media.count), documents=\(documents.count), hasText=\(text != nil))"
  }

  public var debugDescription: String { description }
}
