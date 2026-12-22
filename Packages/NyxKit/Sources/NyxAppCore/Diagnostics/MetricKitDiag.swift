import Foundation
import MetricKit
@preconcurrency import Navia
import NyxData

/// Takes what MetricKit reports of the runs before this one into the diagnostic log: a crash with
/// the signal and the frames of our own images (`binary+0xoffset`), a hang, and a memory limit
/// kill. MetricKit delivers on the device, a day or so later, and nothing leaves it.
final class MetricKitDiag: NSObject, MXMetricManagerSubscriber, Sendable {
  static let maxFrames = 24
  static let maxOomEvents = 5

  private let log: DiagLog
  private let ownImages: Set<String>

  init(log: DiagLog, ownImages: Set<String> = MetricKitDiag.bundledImages()) {
    self.log = log
    self.ownImages = ownImages
  }

  func start() {
    MXMetricManager.shared.add(self)
  }

  func didReceive(_ payloads: [MXDiagnosticPayload]) {
    for payload in payloads {
      for crash in payload.crashDiagnostics ?? [] {
        let signal = crash.signal.map { $0.intValue } ?? 0
        let kind = UInt16((0...31).contains(signal) ? signal : 0)
        log.recordCrash(
          .crashNative, [DiagField(key: .kind, value: kind)],
          frames: Self.frames(of: crash.callStackTree.jsonRepresentation(), in: ownImages),
          at: payload.timeStampEnd)
      }
      for hang in payload.hangDiagnostics ?? [] {
        log.recordCrash(
          .crashHang, [],
          frames: Self.frames(of: hang.callStackTree.jsonRepresentation(), in: ownImages),
          at: payload.timeStampEnd)
      }
    }
  }

  func didReceive(_ payloads: [MXMetricPayload]) {
    for payload in payloads {
      guard let exits = payload.applicationExitMetrics else { continue }
      let kills =
        exits.foregroundExitData.cumulativeMemoryResourceLimitExitCount
        + exits.backgroundExitData.cumulativeMemoryResourceLimitExitCount
      for _ in 0..<min(kills, Self.maxOomEvents) {
        log.recordCrash(.crashOom, [], frames: [], at: payload.timeStampEnd)
      }
    }
  }

  /// The frames of the thread that crashed or hung, innermost first, as `image+0xoffset`: only
  /// those of `images`, so no system library, and only a name that a frame may hold.
  static func frames(of tree: Data, in images: Set<String>) -> [String] {
    guard let object = try? JSONSerialization.jsonObject(with: tree) as? [String: Any],
      let stacks = object["callStacks"] as? [[String: Any]]
    else { return [] }
    let stack = stacks.first { $0["threadAttributed"] as? Bool == true } ?? stacks.first
    var frame = (stack?["callStackRootFrames"] as? [[String: Any]])?.first
    var frames: [String] = []
    while let current = frame, frames.count < maxFrames {
      if let name = current["binaryName"] as? String, images.contains(name),
        let offset = current["offsetIntoBinaryTextSegment"] as? Int, offset >= 0
      {
        frames.append("\(name)+0x\(String(offset, radix: 16))")
      }
      frame = (current["subFrames"] as? [[String: Any]])?.first
    }
    return frames
  }

  /// The names of the app's own binary and of the frameworks embedded in it.
  static func bundledImages() -> Set<String> {
    let executable = Bundle.main.executableURL?.lastPathComponent
    let embedded =
      (try? Bundle.main.privateFrameworksURL.map {
        try FileManager.default.contentsOfDirectory(atPath: $0.path(percentEncoded: false))
      })?.map { URL(filePath: $0).deletingPathExtension().lastPathComponent } ?? []
    return Set(([executable].compactMap { $0 }) + embedded).filter { name in
      name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "_.-".contains($0)) }
    }
  }
}
