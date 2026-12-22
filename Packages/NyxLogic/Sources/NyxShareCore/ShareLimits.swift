/// What the share extension takes from another app, and what the app accepts of a staged share:
/// the iOS form of nyx-android's `ShareIntentParser` caps.
///
/// The extension never reads a file into memory, so the byte caps bound the copies it makes into
/// the app group. The app checks every cap again when it reads the manifest: the manifest and the
/// files are another process's, and so not trusted.
public enum ShareLimits {
  /// The most items a share carries: the composer's selection limit
  /// (`SendAttachmentsUseCase.maxItems`, which `ShareNavigationTests` holds this to).
  public static let maxItems = 10

  /// A shared text longer than this is cut, in UTF-16 code units: the composer refuses what it
  /// cannot send anyway (`ShareIntentParser.MAX_TEXT_CHARS`).
  public static let maxTextCharacters = 20_000

  /// The most bytes of a shared text file the extension reads: a UTF-16 code unit takes at most
  /// three bytes of UTF-8 (an astral character takes four for two units), so this holds every
  /// byte the cut at `maxTextCharacters` can keep.
  public static let maxTextBytes = maxTextCharacters * 3

  /// The most a document may hold: the largest padded blob (`NyxBlob.maxPaddedSize`, which
  /// `ShareNavigationTests` holds this to).
  public static let maxDocumentBytes: Int64 = 104_857_600

  /// The most an image or a video may hold. Android copies nothing at intake and the attach
  /// pipeline takes a video of any size up to its length limit, so this is iOS's own bound on the
  /// copy the extension makes.
  public static let maxMediaBytes: Int64 = 4 * 1_024 * 1_024 * 1_024

  /// The longest display name kept for an item, in characters.
  public static let maxNameCharacters = 255

  /// The longest manifest the app reads.
  public static let maxManifestBytes = 256 * 1_024
}
