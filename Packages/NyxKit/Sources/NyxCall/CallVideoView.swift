import LiveKitWebRTC
import SwiftUI

/// A video surface of the call in progress: the remote picture, or our own preview. The track is
/// read from the engine of the call when the view is made or `token` changes (the call's remote
/// video flag), because the tracks come and go with the negotiation.
public struct CallVideoView: UIViewRepresentable {
  public enum Source { case remote, local }

  /// How the picture sits in the view: filling it, cropped, or whole with bars where its shape
  /// differs, as a shared screen is drawn.
  public enum Fit { case fill, whole }

  let source: Source
  let token: Int
  let fit: Fit

  public init(source: Source, token: Int = 0, fit: Fit = .fill) {
    self.source = source
    self.token = token
    self.fit = fit
  }

  public func makeUIView(context: Context) -> LKRTCMTLVideoView {
    let view = LKRTCMTLVideoView()
    view.videoContentMode = .scaleAspectFill
    return view
  }

  public func updateUIView(_ view: LKRTCMTLVideoView, context: Context) {
    view.videoContentMode = fit == .whole ? .scaleAspectFit : .scaleAspectFill
    let engine = WebRtcMediaEngine.active
    let track = source == .remote ? engine?.remoteVideoTrack : engine?.localVideoTrack
    track?.add(view)
  }
}
