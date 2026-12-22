import os

/// Whether a call holds the app's audio session. The call is its only owner while it does: voice
/// notes, video playback and recording leave the session alone until it lets go.
public enum CallAudioOwnership {
  private static let held = OSAllocatedUnfairLock(initialState: false)

  public static var isHeld: Bool { held.withLock { $0 } }

  public static func set(held value: Bool) {
    held.withLock { $0 = value }
  }
}
