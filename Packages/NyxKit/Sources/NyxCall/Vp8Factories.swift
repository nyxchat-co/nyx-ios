import Foundation
import LiveKitWebRTC

/// The codec set of calls (`docs/protocols/calls.md`, "Media"): Opus for audio, VP8 for video, and
/// nothing else, so the SDP is not a device fingerprint. Hardware encoders may be used because an
/// encoder only processes local input; decoders are software (libvpx), because a peer controls the
/// RTP they read. The factories hide every codec but VP8 from the SDP.
final class Vp8EncoderFactory: NSObject, LKRTCVideoEncoderFactory {
  private let inner = LKRTCDefaultVideoEncoderFactory()

  func createEncoder(_ info: LKRTCVideoCodecInfo) -> LKRTCVideoEncoder? {
    guard info.name.uppercased() == "VP8" else { return nil }
    return inner.createEncoder(info)
  }

  func supportedCodecs() -> [LKRTCVideoCodecInfo] {
    inner.supportedCodecs().filter { $0.name.uppercased() == "VP8" }
  }
}

final class Vp8DecoderFactory: NSObject, LKRTCVideoDecoderFactory {
  private let inner = LKRTCDefaultVideoDecoderFactory()

  func createDecoder(_ info: LKRTCVideoCodecInfo) -> LKRTCVideoDecoder? {
    guard info.name.uppercased() == "VP8" else { return nil }
    return inner.createDecoder(info)
  }

  func supportedCodecs() -> [LKRTCVideoCodecInfo] {
    inner.supportedCodecs().filter { $0.name.uppercased() == "VP8" }
  }
}
