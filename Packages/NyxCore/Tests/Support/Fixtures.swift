import Foundation

/// The shared test fixtures in `Packages/NyxCore/Tests/Fixtures`, for the test targets of NyxCore
/// and NyxKit.
///
/// The files are read from the source tree through `#filePath`. That works for `swift test` on
/// macOS and for `xcodebuild test` on the iOS Simulator, which both run on the build host; it does
/// not work on a device.
public enum Fixtures {
  /// The `Tests/Fixtures` directory.
  public static let directory = URL(filePath: #filePath)
    .deletingLastPathComponent()  // Tests/Support
    .deletingLastPathComponent()  // Tests
    .appending(path: "Fixtures", directoryHint: .isDirectory)

  /// The URL of the fixture `name`, for example `blob_fixture.json`.
  public static func url(_ name: String) -> URL {
    directory.appending(path: name, directoryHint: .notDirectory)
  }

  /// The bytes of the fixture `name`.
  public static func data(_ name: String) throws -> Data {
    try Data(contentsOf: url(name))
  }
}
