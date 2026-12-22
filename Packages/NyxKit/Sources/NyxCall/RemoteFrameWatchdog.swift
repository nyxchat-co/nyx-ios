import LiveKitWebRTC
import os

/// Counts the frames of the remote video track. The track stays attached while the other side's
/// camera is off, and its last frame stays on the surface, so the arrival of frames is the only
/// sign of live video: none for a second means paused, and the next frame is live again.
public final class RemoteFrameWatchdog: NSObject, LKRTCVideoRenderer, Sendable {
  static let silence: TimeInterval = 1

  private let now: @Sendable () -> TimeInterval
  private let lastFrame = OSAllocatedUnfairLock<TimeInterval?>(initialState: nil)

  public init(
    now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
  ) {
    self.now = now
  }

  public var isLive: Bool {
    guard let last = lastFrame.withLock({ $0 }) else { return false }
    return now() - last < Self.silence
  }

  func frameArrived() {
    lastFrame.withLock { $0 = now() }
  }

  public func setSize(_ size: CGSize) {}

  public func renderFrame(_ frame: LKRTCVideoFrame?) {
    if frame != nil { frameArrived() }
  }
}
