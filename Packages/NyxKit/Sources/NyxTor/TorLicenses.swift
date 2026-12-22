import Foundation

/// The licences of the Go code inside go-pt, bundled with it in `Resources/Licenses`:
/// `GoPT-LICENSES.md` (navia's `go-pt/LICENSES.md`, the list of the modules with their versions and
/// licences) and `GoPT-LICENSE-TEXTS.txt` (the LICENSE, COPYING, NOTICE and PATENTS files of
/// each of them, the Apache-2.0 NOTICE files included), since BSD, MIT and Apache-2.0 each ask for
/// their text in every copy of the binary. `THIRD_PARTY_NOTICES.md` at the repository root lists the
/// same modules.
public enum TorLicenses {
  /// The licence files, sorted by name.
  public static var files: [URL] {
    (Bundle.module.urls(forResourcesWithExtension: nil, subdirectory: "Licenses") ?? [])
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
  }
}
