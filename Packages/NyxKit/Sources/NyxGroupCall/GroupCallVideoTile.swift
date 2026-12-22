import LiveKit
import SwiftUI

/// The camera of one participant of the call in progress, or of ourselves when `pid` is nil. It
/// draws nothing while there is no track, so a tile shows it over its avatar. Cameras are drawn as
/// in a mirror: our own front one, and the others', whose facing is not signalled. What the others
/// receive is never mirrored.
public struct GroupCallVideoTile: View {
  private let pid: String?

  public init(pid: String?) {
    self.pid = pid
  }

  public var body: some View {
    if let track = LiveKitGroupCallMedia.active?.cameraTrack(of: pid) {
      SwiftUIVideoView(track, layoutMode: .fill, mirrorMode: pid == nil ? .auto : .mirror)
    }
  }
}

/// The screen a participant of the call in progress shares, drawn whole.
public struct GroupCallScreenVideo: View {
  private let pid: String

  public init(pid: String) {
    self.pid = pid
  }

  public var body: some View {
    if let track = LiveKitGroupCallMedia.active?.screenTrack(of: pid) {
      SwiftUIVideoView(track, layoutMode: .fit)
    }
  }
}
