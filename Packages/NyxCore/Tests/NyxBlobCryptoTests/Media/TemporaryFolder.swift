import Foundation

/// A directory of its own for one test, removed with everything in it when the test's suite value
/// is released: JUnit's `TemporaryFolder` rule, which nyx-android's media tests write files into.
final class TemporaryFolder {
  let url: URL
  private var count = 0

  init(_ name: String) throws {
    url = FileManager.default.temporaryDirectory.appending(
      path: "\(name)-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  }

  deinit {
    try? FileManager.default.removeItem(at: url)
  }

  /// A path in the folder that nothing has used yet; no file is made there.
  func newURL(_ name: String = "file") -> URL {
    count += 1
    return url.appending(path: "\(count)-\(name)", directoryHint: .notDirectory)
  }

  /// A new file in the folder holding `bytes`.
  func newFile(_ bytes: [UInt8], name: String = "file") throws -> URL {
    let file = newURL(name)
    try Data(bytes).write(to: file)
    return file
  }

  /// The bytes of the file at `url`.
  static func bytes(_ url: URL) throws -> [UInt8] {
    [UInt8](try Data(contentsOf: url))
  }
}
