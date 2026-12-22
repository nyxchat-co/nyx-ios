/// The mediator-minted blob id (`docs/protocols/attachments.md`, "Descriptor:
/// `navia-media/1.0/attachment`", `blob`): base64url without padding of 16 random bytes, so exactly
/// 22 characters of `[A-Za-z0-9_-]`, in the canonical spelling `Base64Url` decodes.
///
/// The id is a bearer capability: anyone who holds it can ask for a download grant. It stays
/// in the data layer and out of every log line.
public enum BlobId {
  /// The id's length in characters.
  public static let length = 22

  private static let byteCount = 16

  /// Whether `text` is a blob id: 22 characters of base64url that decode canonically to 16 bytes.
  public static func isValid(_ text: String) -> Bool {
    text.utf8.count == length && Base64Url.decode(text, length: byteCount) != nil
  }
}
