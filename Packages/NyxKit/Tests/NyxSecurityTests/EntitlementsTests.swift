import Foundation
import NyxSecurity
import Testing

/// Pins the Keychain and app group boundary between the app and the notification service
/// extension in `App/Nyx.entitlements` and `NotificationService/NotificationService.entitlements`.
///
/// A Keychain item added without `kSecAttrAccessGroup` lands in the first group of
/// `keychain-access-groups`, so the app lists its private group first: the session keys, the
/// database secret and the PIN verifier then stay out of the extension's reach. The extension lists
/// the shared group only.
///
/// The files are read from the source tree through `#filePath`, like `Fixtures`.
struct EntitlementsTests {
  @Test("the app lists its private Keychain group first, then the shared group")
  func appKeychainAccessGroups() throws {
    let groups = try strings("keychain-access-groups", in: "App/Nyx.entitlements")
    #expect(
      groups == [
        "$(AppIdentifierPrefix)com.nyx.nyxchat",
        "$(AppIdentifierPrefix)com.nyx.nyxchat.shared",
      ]
    )
  }

  @Test("the extension lists only the shared Keychain group")
  func extensionKeychainAccessGroups() throws {
    let groups = try strings(
      "keychain-access-groups",
      in: "NotificationService/NotificationService.entitlements"
    )
    #expect(groups == ["$(AppIdentifierPrefix)com.nyx.nyxchat.shared"])
  }

  @Test("the Keychain stores' private group is the app's first group, which the extension lacks")
  func storesUseAppPrivateGroup() throws {
    let prefix = "$(AppIdentifierPrefix)"
    let privateGroup = KeychainAccessGroup.appPrivate(identifierPrefix: prefix)
    let appGroups = try strings("keychain-access-groups", in: "App/Nyx.entitlements")
    let extensionGroups = try strings(
      "keychain-access-groups",
      in: "NotificationService/NotificationService.entitlements"
    )

    #expect(appGroups.first == privateGroup)
    #expect(!extensionGroups.contains(privateGroup))
    #expect(appGroups.contains(prefix + KeychainAccessGroup.sharedSuffix))
    #expect(extensionGroups == [prefix + KeychainAccessGroup.sharedSuffix])
  }

  @Test("the share extension has an app group and no Keychain group, so it reads no key")
  func shareExtensionEntitlements() throws {
    let data = try Data(
      contentsOf: repositoryRoot.appending(path: "ShareExtension/ShareExtension.entitlements"))
    let entitlements = try #require(
      try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])

    #expect(Set(entitlements.keys) == ["com.apple.security.application-groups"])
    #expect(
      try strings(
        "com.apple.security.application-groups", in: "ShareExtension/ShareExtension.entitlements")
        == ["group.com.nyx.nyxchat"])
  }

  @Test(
    "the app and the extensions are in the one app group",
    arguments: [
      "App/Nyx.entitlements", "NotificationService/NotificationService.entitlements",
      "ShareExtension/ShareExtension.entitlements",
    ]
  )
  func applicationGroups(path: String) throws {
    let groups = try strings("com.apple.security.application-groups", in: path)
    #expect(groups == ["group.com.nyx.nyxchat"])
  }
}

/// The root of the nyx-ios repository.
private let repositoryRoot = URL(filePath: #filePath)
  .deletingLastPathComponent()  // Tests/NyxSecurityTests
  .deletingLastPathComponent()  // Tests
  .deletingLastPathComponent()  // Packages/NyxKit
  .deletingLastPathComponent()  // Packages
  .deletingLastPathComponent()  // the repository

/// The string array under `key` in the entitlements file at `path`, relative to the repository.
private func strings(_ key: String, in path: String) throws -> [String] {
  let data = try Data(contentsOf: repositoryRoot.appending(path: path))
  let entitlements = try #require(
    try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
  )
  return try #require(entitlements[key] as? [String])
}
