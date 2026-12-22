import Foundation
import NyxDomain
import NyxTestSupport
import Testing

@testable import NyxData

/// `MediaQualityRepositoryImpl`, over the in-memory preferences of the auto-download settings:
/// nyx-android's `MediaQualityRepositoryImplTest`. Standard until the user chooses, the key and the
/// name it keeps, a damaged entry reading as Standard, and a failed read or write let through.
@Suite
struct MediaQualityRepositoryImplTests {
  private let preferences = InMemoryAutoDownloadPreferences()

  private func repository() -> MediaQualityRepositoryImpl {
    MediaQualityRepositoryImpl(preferences: preferences)
  }

  @Test("the level is Standard until the user chooses one, and nothing is written")
  func standardByDefault() throws {
    #expect(try repository().quality() == .standard)
    #expect(MediaQuality.default == .standard)
    #expect(preferences.values.isEmpty)
  }

  @Test("the level is kept for a new instance, under media_quality, as its name")
  func keepsTheLevel() throws {
    try repository().setQuality(.hd)
    #expect(preferences.values == ["media_quality": "HD"])
    #expect(try repository().quality() == .hd)

    try repository().setQuality(.standard)
    #expect(preferences.values == ["media_quality": "STANDARD"])
    #expect(try repository().quality() == .standard)
  }

  @Test("a name this build does not know, in any other letters, reads as Standard")
  func aDamagedEntryReadsAsStandard() throws {
    for damaged in ["", "hd", "Hd", "UHD", " HD", "HD\n", "H\u{FF24}", "standard"] {
      preferences.values = ["media_quality": damaged]
      #expect(try repository().quality() == .standard, "entry: \(damaged.debugDescription)")
    }
  }

  @Test("a preferences read that throws is thrown, and so is a write")
  func failuresAreLetThrough() {
    let failing = MediaQualityRepositoryImpl(preferences: ThrowingPreferences())

    #expect(throws: ThrowingPreferences.Failure.self) { try failing.quality() }
    #expect(throws: ThrowingPreferences.Failure.self) { try failing.setQuality(.hd) }
  }

  @Test("a write the preferences refuse leaves the stored level as it was")
  func aRefusedWriteChangesNothing() throws {
    try repository().setQuality(.hd)
    let refusing = MediaQualityRepositoryImpl(preferences: ThrowingPreferences())

    #expect(throws: ThrowingPreferences.Failure.self) { try refusing.setQuality(.standard) }
    #expect(try repository().quality() == .hd)
  }
}

/// The level over the app's real preferences, which a device wipe clears.
@Suite
struct MediaQualityWipeTests {
  @Test("the level lives in the encrypted preferences, and a wipe gives back Standard")
  func aWipeClearsTheLevel() throws {
    let keychain = PreferencesKeychain()
    let secure = securePreferences(keychain)
    let repository = MediaQualityRepositoryImpl(
      preferences: UserAutoDownloadPreferences(preferences: secure))
    try repository.setQuality(.hd)
    #expect(keychain.values["media_quality"] == .string("HD"))
    #expect(try repository.quality() == .hd)

    try secure.clearUserData()

    #expect(keychain.values["media_quality"] == nil)
    #expect(try repository.quality() == .standard)
  }

  @Test("a level that cannot be read throws, and is not read as Standard")
  func anUnreadableLevelThrows() {
    let keychain = PreferencesKeychain()
    keychain.refuseEverything(true)
    let repository = MediaQualityRepositoryImpl(
      preferences: UserAutoDownloadPreferences(preferences: securePreferences(keychain)))

    #expect(throws: PreferencesKeychain.refusal) { try repository.quality() }
  }
}
