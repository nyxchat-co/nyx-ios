import Foundation
import NyxDomain
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// `LinkPreviewSettingRepositoryImpl`, over the in-memory preferences of the auto-download
/// settings: off until the user turns it on, the key and the two texts it keeps, a damaged entry
/// reading as off, and a failed read or write let through.
@Suite(.timeLimit(.minutes(1)))
struct LinkPreviewSettingRepositoryImplTests {
  private let preferences = InMemoryAutoDownloadPreferences()

  private func repository() -> LinkPreviewSettingRepositoryImpl {
    LinkPreviewSettingRepositoryImpl(preferences: preferences)
  }

  @Test("previews are off until the user turns them on")
  func offByDefault() throws {
    #expect(try repository().isEnabled() == false)
    #expect(preferences.values.isEmpty)
  }

  @Test("the gate in front of the fetcher fetches nothing while the setting was never touched")
  func fetchesNothingUntilTheUserChooses() async throws {
    let source = RecordingLinkPreviewSource()
    let useCase = BuildLinkPreviewUseCase(
      setting: repository(), source: source, network: FakeNetworkConnectivityRepository())

    #expect(try await useCase(.init(url: "https://example.org/a", isWhistle: false)) == nil)
    #expect(source.fetched.isEmpty)

    try repository().setEnabled(true)
    _ = try await useCase(.init(url: "https://example.org/a", isWhistle: false))
    #expect(source.fetched == ["https://example.org/a"])
  }

  @Test("the switch is kept for a new instance, under link_previews_enabled, as true or false")
  func keepsTheSwitch() throws {
    try repository().setEnabled(true)
    #expect(preferences.values == ["link_previews_enabled": "true"])
    #expect(try repository().isEnabled())

    try repository().setEnabled(false)
    #expect(preferences.values == ["link_previews_enabled": "false"])
    #expect(try repository().isEnabled() == false)
  }

  @Test("anything but true, in exactly those letters, reads as off")
  func aDamagedEntryReadsAsOff() throws {
    for damaged in ["", "TRUE", "True", "1", "yes", " true", "true\n", "tru\u{E9}", "false"] {
      preferences.values = ["link_previews_enabled": damaged]
      #expect(try repository().isEnabled() == false, "entry: \(damaged.debugDescription)")
    }
  }

  @Test("a preferences read that throws is thrown, and so is a write")
  func failuresAreLetThrough() {
    let failing = LinkPreviewSettingRepositoryImpl(preferences: ThrowingPreferences())

    #expect(throws: ThrowingPreferences.Failure.self) { try failing.isEnabled() }
    #expect(throws: ThrowingPreferences.Failure.self) { try failing.setEnabled(false) }
  }
}

/// The switch over the app's real preferences, which a device wipe clears.
@Suite(.timeLimit(.minutes(1)))
struct LinkPreviewSettingWipeTests {
  @Test("the switch lives in the encrypted preferences, and a wipe gives back the default")
  func aWipeClearsTheSwitch() throws {
    let keychain = PreferencesKeychain()
    let secure = securePreferences(keychain)
    let repository = LinkPreviewSettingRepositoryImpl(
      preferences: UserAutoDownloadPreferences(preferences: secure))
    try repository.setEnabled(true)
    #expect(keychain.values["link_previews_enabled"] == .string("true"))
    #expect(try repository.isEnabled())

    try secure.clearUserData()

    #expect(keychain.values["link_previews_enabled"] == nil)
    #expect(try repository.isEnabled() == false)
  }

  @Test("a switch that cannot be read throws, so the gate in front of the fetch fails closed")
  func anUnreadableSwitchThrows() {
    let keychain = PreferencesKeychain()
    keychain.refuseEverything(true)
    let repository = LinkPreviewSettingRepositoryImpl(
      preferences: UserAutoDownloadPreferences(preferences: securePreferences(keychain)))

    #expect(throws: PreferencesKeychain.refusal) { try repository.isEnabled() }
  }
}

/// Preferences whose every read and write throws.
struct ThrowingPreferences: AutoDownloadPreferences {
  struct Failure: Error {}

  func getString(_ key: String) throws -> String? { throw Failure() }
  func putString(_ key: String, _ value: String) throws { throw Failure() }
  func putStrings(_ values: [String: String]) throws { throw Failure() }
}

/// A `LinkPreviewSource` that records what it was asked to fetch and finds no page.
private final class RecordingLinkPreviewSource: LinkPreviewSource, @unchecked Sendable {
  private let lock = NSLock()
  private var urls: [String] = []

  var fetched: [String] { lock.withLock { urls } }

  func fetch(_ url: String) async throws -> LinkPreview? {
    lock.withLock { urls.append(url) }
    return nil
  }
}
