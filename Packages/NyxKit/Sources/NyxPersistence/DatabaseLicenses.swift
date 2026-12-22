import Foundation

/// The licences of the database's third-party code, bundled with it in `Resources/Licenses`:
/// GRDB's MIT licence (`GRDB-LICENSE.txt`, the vendored `Packages/Vendor/GRDB/LICENSE`) and
/// SQLCipher's licence (`SQLCipher-LICENSE.md`, the `LICENSE.md` of SQLCipher.swift 4.20.0), each
/// of which asks for its text in every copy of the software. `THIRD_PARTY_NOTICES.md` at the
/// repository root carries the same notices.
enum DatabaseLicenses {
  /// The licence files, sorted by name.
  static var files: [URL] {
    (Bundle.module.urls(forResourcesWithExtension: nil, subdirectory: "Licenses") ?? [])
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
  }
}
