import Foundation

/// A `FileManager` that records the file protection asked for each path it makes (a directory or
/// a file) or sets the attributes of, in order, and then does what `FileManager` does: for the
/// tests of the stores that keep files, since the simulator keeps no protection class, so what it
/// reports cannot show one is missing.
public final class RecordingFileManager: FileManager, @unchecked Sendable {
  /// One directory or file made, or one path's attributes set, with the protection it asked for.
  public struct Request: Equatable {
    public let path: String
    public let protection: FileProtectionType?

    public init(path: String, protection: FileProtectionType?) {
      self.path = path
      self.protection = protection
    }
  }

  private let lock = NSLock()
  private var recorded: [Request] = []
  // The calls `FileManager` makes to itself while it creates a directory or a file are not
  // recorded
  private var creating = false

  public override init() {
    super.init()
  }

  /// Every request so far, oldest first.
  public var requests: [Request] { lock.withLock { recorded } }

  public override func createDirectory(
    at url: URL, withIntermediateDirectories createIntermediates: Bool,
    attributes: [FileAttributeKey: Any]? = nil
  ) throws {
    record(url.path(percentEncoded: false), attributes)
    lock.withLock { creating = true }
    defer { lock.withLock { creating = false } }
    try super.createDirectory(
      at: url, withIntermediateDirectories: createIntermediates, attributes: attributes)
  }

  public override func createFile(
    atPath path: String, contents data: Data?, attributes attr: [FileAttributeKey: Any]? = nil
  ) -> Bool {
    record(path, attr)
    lock.withLock { creating = true }
    defer { lock.withLock { creating = false } }
    return super.createFile(atPath: path, contents: data, attributes: attr)
  }

  public override func setAttributes(
    _ attributes: [FileAttributeKey: Any], ofItemAtPath path: String
  ) throws {
    record(path, attributes)
    try super.setAttributes(attributes, ofItemAtPath: path)
  }

  private func record(_ path: String, _ attributes: [FileAttributeKey: Any]?) {
    let protection = attributes?[.protectionKey] as? FileProtectionType
    lock.withLock {
      guard !creating else { return }
      recorded.append(Request(path: path, protection: protection))
    }
  }
}
