import Foundation
import NyxFoundation
import NyxNetwork

/// `PushAllowedMirror` in a file of the app's own `Library/Application Support`, with the
/// protection `completeUntilFirstUserAuthentication`: the Keychain item of the privacy level is
/// readable only while the phone is unlocked, and a launch for a VoIP push on a locked phone must
/// still know whether the level allows push. It holds one byte, is excluded from backups, and its
/// name says nothing. Nothing here logs.
final class FilePushAllowedMirror: PushAllowedMirror {
  static let fileName = "nyx_p.bin"

  private let url: URL

  init(directory: URL) {
    url = directory.appending(path: Self.fileName, directoryHint: .notDirectory)
  }

  func current() -> Bool? {
    guard let data = try? Data(contentsOf: url), data.count == 1 else { return nil }
    switch data[0] {
    case 1: return true
    case 0: return false
    default: return nil
    }
  }

  func save(_ allowed: Bool) {
    do {
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data([allowed ? 1 : 0]).write(
        to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
      try? url.excludeFromBackup()
    } catch {
      if !allowed { try? FileManager.default.removeItem(at: url) }
    }
  }
}
