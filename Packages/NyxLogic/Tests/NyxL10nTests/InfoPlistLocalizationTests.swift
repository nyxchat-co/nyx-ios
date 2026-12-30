import Foundation
import Testing

@testable import NyxL10n

/// Pins the languages the app and the notification service extension declare, and the
/// localization of the usage descriptions in `App/InfoPlist.xcstrings`.
struct InfoPlistLocalizationTests {
  /// The uses each usage description names: the system shows it for every one of them.
  static let usesOfPermissions = [
    "NSCameraUsageDescription": ["photos", "videos", "QR codes"],
    "NSMicrophoneUsageDescription": ["voice messages", "the sound of the videos"],
    // The phone-to-phone transfer sends on one phone and receives on the other.
    "NSLocalNetworkUsageDescription": ["send your account", "receive it"],
    // The share sheet's Save Image writes a saved attachment and the invite's QR image alike.
    "NSPhotoLibraryAddUsageDescription": ["photo or video", "QR code of your invite"],
  ]

  @Test(
    "the app and the extension declare the 13 languages, with English as the development one",
    arguments: ["App/Info.plist", "NotificationService/Info.plist"]
  )
  func localizations(path: String) throws {
    let info = try infoPlist(path)
    #expect(info["CFBundleDevelopmentRegion"] as? String == "en")
    let localizations = try #require(info["CFBundleLocalizations"] as? [String])
    #expect(Set(localizations) == Set(AppLanguage.allCases.map(\.rawValue)))
    #expect(localizations.count == AppLanguage.allCases.count)
  }

  @Test("InfoPlist.xcstrings holds every usage description of App/Info.plist, in its English")
  func usageDescriptions() throws {
    let info = try infoPlist("App/Info.plist")
    let catalog = try Catalog.load("App/InfoPlist.xcstrings")
    let usageKeys = info.keys.filter { $0.hasSuffix("UsageDescription") }

    #expect(catalog.sourceLanguage == "en")
    #expect(Set(catalog.strings.keys) == Set(usageKeys))
    for key in usageKeys {
      let english = catalog.strings[key]?.localizations?["en"]?.stringUnit?.value
      #expect(english == info[key] as? String, "\(key)")
    }
  }

  @Test(
    "the camera, microphone, local network and photo library descriptions name every use of their permission"
  )
  func descriptionsNameEveryUse() throws {
    let info = try infoPlist("App/Info.plist")
    for (key, uses) in Self.usesOfPermissions {
      let description = try #require(info[key] as? String, "\(key)")
      for use in uses {
        #expect(description.contains(use), "\(key) does not name \(use): \(description)")
      }
    }
  }

  @Test("every usage description is in the 13 languages")
  func descriptionsTranslated() throws {
    let catalog = try Catalog.load("App/InfoPlist.xcstrings")
    for (key, entry) in catalog.strings {
      let texts = (entry.localizations ?? [:]).compactMapValues { $0.stringUnit?.value }
      #expect(Set(texts.keys) == Set(AppLanguage.allCases.map(\.rawValue)), "\(key)")
      #expect(Set(texts.values).count == texts.count, "\(key) repeats a text")
    }
  }

  /// The property list at `path`, relative to the repository.
  private func infoPlist(_ path: String) throws -> [String: Any] {
    let data = try Data(contentsOf: repositoryRoot.appending(path: path))
    return try #require(
      try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    )
  }
}
