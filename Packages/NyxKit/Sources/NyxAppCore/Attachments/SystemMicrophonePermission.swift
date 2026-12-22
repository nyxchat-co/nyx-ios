import FeatureChat
import NyxAttachments
import NyxDesignSystem
import UIKit

/// The chat mic's grant (`MicrophonePermission`) over the attachment layer's `MicrophoneAccess`,
/// `AVAudioApplication`'s record permission outside tests (`SystemMicrophoneAccess`), the same one
/// the voice recorder checks; Settings opens on Nyx's own page. nyx-android's `RECORD_AUDIO` checks
/// and `openAppDetailsSettings`.
@MainActor
public final class SystemMicrophonePermission: MicrophonePermission {
  private let access: any MicrophoneAccess
  private let openURL: @MainActor (URL) -> Bool

  /// `openURL` opens a URL and says whether it did: `UIApplication.open` outside tests.
  init(access: any MicrophoneAccess, openURL: @escaping @MainActor (URL) -> Bool) {
    self.access = access
    self.openURL = openURL
  }

  /// The app's: the record permission of `AVAudioApplication`, and Settings through
  /// `UIApplication`.
  public convenience init() {
    self.init(
      access: SystemMicrophoneAccess(),
      openURL: { url in
        guard UIApplication.shared.canOpenURL(url) else { return false }
        UIApplication.shared.open(url)
        return true
      })
  }

  public var isGranted: Bool { access.isGranted }

  public func request() async -> Bool {
    await access.request()
  }

  public func openSettings() -> Bool {
    guard let url = URL(string: UIApplication.openSettingsURLString) else { return false }
    return openURL(url)
  }
}
