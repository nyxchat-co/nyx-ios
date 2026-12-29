import NyxDomain
import UIKit

/// What the call on screen asks of the display: to stay on over a picture, and to go dark against
/// the ear while a voice plays on the earpiece.
struct CallDisplay: Equatable {
  var staysOn = false
  var darkensAtTheEar = false
}

extension CallDisplay {
  /// `showsVideo` is a picture on either side: our camera on, or frames of theirs arriving.
  init(_ call: CallState, showsVideo: Bool, route: CallAudioRoute) {
    guard call.holdsLockClose else { return }
    staysOn = showsVideo
    darkensAtTheEar = !showsVideo && route == .earpiece
  }

  init(_ group: GroupCallState) {
    guard group.phase != .idle, group.phase != .ended else { return }
    staysOn =
      group.controls.camera || group.screenSharer != nil
      || group.participants.contains(where: \.camera)
  }

  /// The idle timer as the call found it, which a backup or a transfer may hold off by itself. Kept
  /// by the process and not by a view: the root is made again when the app's language changes side.
  @MainActor private static var idleTimerBefore: Bool?

  @MainActor func apply() {
    let app = UIApplication.shared
    if staysOn {
      if Self.idleTimerBefore == nil { Self.idleTimerBefore = app.isIdleTimerDisabled }
      app.isIdleTimerDisabled = true
    } else if let before = Self.idleTimerBefore {
      // One that ended during the call has let the timer go already
      app.isIdleTimerDisabled = before && app.isIdleTimerDisabled
      Self.idleTimerBefore = nil
    }
    UIDevice.current.isProximityMonitoringEnabled = darkensAtTheEar
  }
}
