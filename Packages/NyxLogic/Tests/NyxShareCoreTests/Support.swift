import Foundation
import Testing

/// The root of the nyx-ios repository, for the files the tests read from the source tree through
/// `#filePath`, like `Fixtures`.
let repositoryRoot = URL(filePath: #filePath)
  .deletingLastPathComponent()  // Tests/NyxShareCoreTests
  .deletingLastPathComponent()  // Tests
  .deletingLastPathComponent()  // Packages/NyxLogic
  .deletingLastPathComponent()  // Packages
  .deletingLastPathComponent()  // the repository

/// The text of the file at `path`, relative to the repository.
func sourceText(_ path: String) throws -> String {
  try String(contentsOf: repositoryRoot.appending(path: path), encoding: .utf8)
}

/// The property list at `path`, relative to the repository.
func propertyList(_ path: String) throws -> [String: Any] {
  let data = try Data(contentsOf: repositoryRoot.appending(path: path))
  return try #require(
    try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
  )
}
