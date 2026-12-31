import Foundation
import NyxFoundation
import NyxNetwork

/// `PushAllowedMirror` in a file of the app's own `Library/Application Support`, with the
/// protection `completeUntilFirstUserAuthentication`: the Keychain item of the privacy level is
/// readable only while the phone is unlocked, and a launch for a VoIP push on a locked phone must
/// still know whether the level allows push. It holds one byte, is excluded from backups, and its
/// name says nothing. Nothing here logs.
///
/// A second file of the same kind says whether the level is Standard, which a Decline on a locked
/// phone reads before it sends anything to the mediator.
final class FilePushAllowedMirror: PushAllowedMirror {
  static let fileName = "nyx_p.bin"
  static let directFileName = "nyx_r.bin"

  private let url: URL
  private let directURL: URL

  init(directory: URL) {
    url = directory.appending(path: Self.fileName, directoryHint: .notDirectory)
    directURL = directory.appending(path: Self.directFileName, directoryHint: .notDirectory)
  }

  func current() -> Bool? { Self.read(url) }

  func save(_ allowed: Bool) {
    if !Self.write(allowed, to: url), !allowed { try? FileManager.default.removeItem(at: url) }
  }

  func isDirect() -> Bool { Self.read(directURL) == true }

  func saveDirect(_ direct: Bool) {
    if !Self.write(direct, to: directURL) { try? FileManager.default.removeItem(at: directURL) }
  }

  private static func read(_ url: URL) -> Bool? {
    guard let data = try? Data(contentsOf: url), data.count == 1 else { return nil }
    switch data[0] {
    case 1: return true
    case 0: return false
    default: return nil
    }
  }

  private static func write(_ value: Bool, to url: URL) -> Bool {
    do {
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data([value ? 1 : 0]).write(
        to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
      try? url.excludeFromBackup()
      return true
    } catch {
      return false
    }
  }
}
