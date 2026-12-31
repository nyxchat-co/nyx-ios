import FeatureSettings
import Foundation
import NyxTor

/// What the licences screen shows: the repository's `THIRD_PARTY_NOTICES.md`, bundled in
/// `Resources/Licenses`, and under it the texts of go-pt's Go modules, which the notices point to.
enum AppLicences {
  static let blocks = LicenceBlocks.shown(LicenceBlocks.parse(text))

  static var text: String {
    let notices = Bundle.module.url(
      forResource: "THIRD_PARTY_NOTICES", withExtension: "md", subdirectory: "Licenses")
    let goTexts = TorLicenses.files.first { $0.lastPathComponent == "GoPT-LICENSE-TEXTS.txt" }
      .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
      .map { "## Licence texts of the Go modules\n\n```\n\($0)\n```" }
    return [notices.flatMap { try? String(contentsOf: $0, encoding: .utf8) }, goTexts]
      .compactMap { $0 }
      .joined(separator: "\n\n")
  }
}
