import Foundation
import Testing

@testable import NyxAppCore

@Suite
struct MetricKitDiagTests {
  private static let images: Set<String> = ["Nyx", "NyxKit"]

  private static func tree(_ frames: [(name: String, offset: Int)], threadAttributed: Bool = true)
    -> Data
  {
    var chain: [String: Any]?
    for frame in frames.reversed() {
      var node: [String: Any] = [
        "binaryName": frame.name, "offsetIntoBinaryTextSegment": frame.offset, "address": 1,
      ]
      if let chain { node["subFrames"] = [chain] }
      chain = node
    }
    let stack: [String: Any] = [
      "threadAttributed": threadAttributed, "callStackRootFrames": chain.map { [$0] } ?? [],
    ]
    return try! JSONSerialization.data(withJSONObject: ["callStacks": [stack]])
  }

  @Test("the frames are the app's own images, innermost first, as image+0xoffset")
  func ownFramesOnly() {
    let data = Self.tree([
      ("libsystem_kernel.dylib", 0x10), ("NyxKit", 0x2f40), ("UIKitCore", 0x99), ("Nyx", 0x1f3a),
    ])

    #expect(MetricKitDiag.frames(of: data, in: Self.images) == ["NyxKit+0x2f40", "Nyx+0x1f3a"])
  }

  @Test("at most 24 frames are kept")
  func capsTheFrames() {
    let data = Self.tree((0..<40).map { ("Nyx", $0) })

    #expect(MetricKitDiag.frames(of: data, in: Self.images).count == 24)
  }

  @Test("a tree that is not a call stack tree gives no frames")
  func readsNothingFromJunk() {
    #expect(MetricKitDiag.frames(of: Data("not json".utf8), in: Self.images).isEmpty)
    #expect(MetricKitDiag.frames(of: Data("{}".utf8), in: Self.images).isEmpty)
  }
}
