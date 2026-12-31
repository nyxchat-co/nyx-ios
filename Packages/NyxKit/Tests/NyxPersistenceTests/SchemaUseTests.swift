import Foundation
import Testing

/// Ratchet for a database nothing erases: `AppDatabaseSchemaTests` holds `AppDatabaseSchema` to
/// what it does; this test holds the sources to using it: the app's database opens through
/// `AppDatabaseSchema.apply(to:)`, and a later change cannot bring GRDB's
/// `eraseDatabaseOnSchemaChange` or an `erase()` in and wipe the messages and attachment keys.
/// nyx-android has no counterpart.
///
/// The sources are read as text, without their comments, from `App`, `NotificationService`,
/// `Packages/NyxKit/Sources` and `Packages/NyxLogic/Sources`; the vendored GRDB, which declares what
/// it erases with, is not read.
struct SchemaUseTests {
  static let databaseFile = "Packages/NyxKit/Sources/NyxPersistence/Database/NyxDatabase.swift"
  static let schemaFile = "Packages/NyxKit/Sources/NyxPersistence/Schema/AppDatabaseSchema.swift"
  /// The device wipe's call is `InstallReset.erase()`, which removes the files and keys of the
  /// install, not a database's tables.
  static let deviceWipeFile = "Packages/NyxKit/Sources/NyxData/Backup/DeviceWipeImpl.swift"
  /// `UnfinishedJoin.erase` runs the device wipe on a linked device whose join did not finish.
  static let joinFile = "Packages/NyxKit/Sources/NyxData/Devices/JoinAccountUseCase.swift"
  /// `PresenceCheck.erase()` runs the device wipe once the presence deadline has passed: at launch
  /// and at each later look.
  static let appDelegateFile = "Packages/NyxKit/Sources/NyxAppCore/AppDelegate.swift"
  static let processStartFile = "Packages/NyxKit/Sources/NyxAppCore/Container/ProcessStart.swift"
  static let scannedDirectories = [
    "App", "NotificationService", "Packages/NyxKit/Sources", "Packages/NyxLogic/Sources",
  ]
  static var destructive: Regex<Substring> {
    /\.erase\(|eraseDatabaseOnSchemaChange|dropAllDatabaseObjects/
  }

  @Test("the database opens through the schema of the app's database")
  func databaseUsesSchema() throws {
    let source = try Self.code(Self.databaseFile)

    #expect(source.contains("applySchema: { try AppDatabaseSchema.apply(to: $0) }"))
    // The default of the testing seam, whatever the line breaks
    let flat = source.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    #expect(flat.contains("= { try AppDatabaseSchema.apply(to: $0) },"))
    #expect(source.contains("try applySchema(pool)"))
  }

  @Test("nothing erases a database")
  func nothingErases() throws {
    var found: [String] = []
    for file in try Self.swiftFiles() {
      let lines = try Self.code(file).split(separator: "\n", omittingEmptySubsequences: false)
      for line in lines where line.contains(Self.destructive) {
        found.append("\(file) -> \(line.trimmingCharacters(in: .whitespaces))")
      }
    }

    #expect(
      found == [
        "\(Self.appDelegateFile) -> _ = await presence.erase()",
        "\(Self.processStartFile) -> Task { await check.erase() }",
        "\(Self.deviceWipeFile) -> do { try installReset.erase() } catch { first = error }",
        "\(Self.joinFile) -> if try await unfinished.erase(tell: tell, problem: problem) {",
      ])
  }

  @Test("comments do not count")
  func commentsDoNotCount() {
    let code = Self.removingComments(
      """
      let a = 1  // writer.erase()
      /* writer.erase() */ let b = "// not a comment"
      /// eraseDatabaseOnSchemaChange
      let c = "\\"" // .erase(
      """)

    #expect(!code.contains(Self.destructive))
    #expect(code.contains("let b = \"// not a comment\""))
    #expect(code.contains("let c = \"\\\"\""))
  }

  /// The Swift files under `scannedDirectories`, relative to the repository.
  static func swiftFiles() throws -> [String] {
    var files: [String] = []
    for directory in scannedDirectories {
      let root = repositoryRoot.appending(path: directory, directoryHint: .isDirectory)
      let enumerator = try #require(
        FileManager.default.enumerator(atPath: root.path(percentEncoded: false)))
      for case let path as String in enumerator where path.hasSuffix(".swift") {
        files.append("\(directory)/\(path)")
      }
    }
    #expect(files.contains(schemaFile))
    return files.sorted()
  }

  /// The text of `file`, relative to the repository, without its comments.
  static func code(_ file: String) throws -> String {
    removingComments(
      try String(contentsOf: repositoryRoot.appending(path: file), encoding: .utf8))
  }

  /// `source` without its `//` and `/* */` comments; string literals are kept as they are.
  static func removingComments(_ source: String) -> String {
    var result = ""
    var characters = source.makeIterator()
    var inString = false
    var pending: Character?
    while let character = pending ?? characters.next() {
      pending = nil
      if inString {
        result.append(character)
        if character == "\\" {
          if let escaped = characters.next() { result.append(escaped) }
        } else if character == "\"" {
          inString = false
        }
        continue
      }
      if character == "\"" {
        inString = true
        result.append(character)
        continue
      }
      guard character == "/" else {
        result.append(character)
        continue
      }
      switch characters.next() {
      case "/":
        while let next = characters.next(), next != "\n" {}
        result.append("\n")
      case "*":
        var previous: Character?
        while let next = characters.next() {
          if previous == "*" && next == "/" { break }
          previous = next
        }
      case let next?:
        result.append(character)
        pending = next
      case nil:
        result.append(character)
      }
    }
    return result
  }
}
