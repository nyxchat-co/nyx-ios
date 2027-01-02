import Foundation
@preconcurrency import Navia
import NyxNavia
import NyxTestSupport
import Testing

@testable import NyxAppCore
@testable import NyxData
@testable import NyxPersistence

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

  /// A failure that speaks of people and a crash whose call stack tree holds their names, through
  /// the two ways of the app into the log: what a report is sealed from keeps the code, the numbers
  /// and our own frames.
  @Test("a report says what failed and where, and nothing of what the failure spoke of")
  func reportCarriesNothingPrivate() async throws {
    let secrets = [
      "Ana Petrovic", "did:peer:2.Ez6LSbyPrivate.Vz6MkPrivate", "see you at the bridge",
      "eyJhbGciOiJFZERTQSJ9.payload.signature", "nyxprivateaddress.onion", "192.168.1.24",
      "/var/mobile/Containers/Data/Application/attachments/photo.jpg",
    ]
    let folder = TemporaryFolder("MetricKitDiagTests")
    let database = try NyxDatabase.open(
      passphraseProvider: FakeDatabasePassphraseProvider(
        passphrase: Array(repeating: 7, count: 32)),
      directory: folder.url)
    defer { try? database.close() }
    let log = DiagLog(store: { DiagEventStore(database: database) }, slotDirectory: folder.url)

    let failure = DidCommError.PackingError(message: secrets.joined(separator: " "))
    log.record(
      .naviaErr,
      [
        DiagField(key: .op, value: UInt16(Diag.opPack)),
        DiagField(key: .err, value: UInt16(Diag.naviaErr(failure))),
      ])
    let tree = Self.tree(secrets.map { ($0, 0x10) } + [("Nyx", 0x1f3a)])
    log.recordCrash(
      .crashNative, [DiagField(key: .kind, value: 11)],
      frames: MetricKitDiag.frames(of: tree, in: Self.images), at: Date())

    let report = await log.lines().joined(separator: "\n")
    let sealed = try await log.seal(platform: 1, build: 103, os: 26, level: 2)

    for secret in secrets { #expect(!report.contains(secret)) }
    #expect(report.contains(#""c":"navia.err","f":{"op":1,"err":7}"#))
    #expect(report.contains(#""st":["Nyx+0x1f3a"]"#))
    #expect(sealed.events == 2)
    #expect(sealed.dropped == 0)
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
