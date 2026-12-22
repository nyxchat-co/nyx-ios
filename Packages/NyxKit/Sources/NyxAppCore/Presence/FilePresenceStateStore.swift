import Foundation
import NyxDomain
import NyxFoundation

/// `PresenceStateStore` in a file of the app's own `Library/Application Support`.
///
/// The file has the protection `completeUntilFirstUserAuthentication`, not the Keychain: the
/// Keychain items of the app are readable only while the phone is unlocked, and a launch in the
/// background of a locked phone must still read the deadline. It is excluded from backups, so a
/// restored install starts with the check off. The name says nothing. Nothing here logs.
final class FilePresenceStateStore: PresenceStateStore {
  static let fileName = "nyx_state.bin"

  private let url: URL

  init(directory: URL) {
    url = directory.appending(path: Self.fileName, directoryHint: .notDirectory)
  }

  func current() -> PresenceState? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONDecoder().decode(PresenceState.self, from: data)
  }

  func save(_ state: PresenceState) -> Bool {
    do {
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      let data = try JSONEncoder().encode(state)
      try data.write(
        to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
      try? url.excludeFromBackup()
      return true
    } catch {
      return false
    }
  }

  func delete() -> Bool {
    do {
      try FileManager.default.removeItem(at: url)
      return true
    } catch CocoaError.fileNoSuchFile {
      return true
    } catch CocoaError.fileReadNoSuchFile {
      return true
    } catch {
      return false
    }
  }
}
