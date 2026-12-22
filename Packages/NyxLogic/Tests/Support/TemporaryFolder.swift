import Foundation

/// A directory of its own under the temporary directory, removed with everything in it when the
/// value goes away. The directory is not made: the code under test makes it, or the test does.
public final class TemporaryFolder: Sendable {
  public let url: URL

  /// A new path, `<prefix>-<UUID>` under the temporary directory.
  public init(_ prefix: String = "NyxTests") {
    url = FileManager.default.temporaryDirectory
      .appending(path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
  }

  deinit {
    try? FileManager.default.removeItem(at: url)
  }

  /// The paths of every regular file under `directory`, relative to it, sorted.
  public func files(under directory: URL) -> [String] {
    let base = directory.resolvingSymlinksInPath().path(percentEncoded: false)
    guard
      let enumerator = FileManager.default.enumerator(
        at: directory, includingPropertiesForKeys: [.isRegularFileKey])
    else { return [] }
    var paths: [String] = []
    for case let file as URL in enumerator {
      guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else {
        continue
      }
      let path = file.resolvingSymlinksInPath().path(percentEncoded: false)
      paths.append(String(path.dropFirst(base.hasSuffix("/") ? base.count : base.count + 1)))
    }
    return paths.sorted()
  }
}
