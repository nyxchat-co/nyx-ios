import Foundation
@preconcurrency import Navia
import Testing

/// The round trip of navia's `ios/SPMSmoke`, through this package: the installed
/// navia_coreFFI.xcframework and the Swift bindings of the same build, linked the way the app
/// links them, from a Swift 6 module.
///
/// Every record and enum of the API crosses the FFI here as well: DidCommMessage, KeyValue and
/// DidCommError travel as buffers whose layout the UniFFI API checksums do not cover, so bindings
/// whose fields or variants differ from the library's pass fetch.sh's contract check and fail here.
struct NaviaBindingsSmokeTests {
  // The time limit turns a hung FFI call into a failure instead of a test run that never ends.
  @Test(
    "open, generateDid, packDirect, unpack, the batch calls and an error through navia_coreFFI",
    .timeLimit(.minutes(1))
  )
  func openGenerateDidPackUnpack() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("NaviaBindingsSmokeTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let databasePath = directory.appendingPathComponent("navia.db").path

    // A fixed test seed; the app keeps a random one in the Keychain.
    let navia = DidComInterface(path: databasePath)
    try await navia.open(path: databasePath, seed: Data(repeating: 42, count: 32))
    let did = try await navia.generateDid(uri: "https://example.com/didcomm", routingKeys: [])

    let content = "Hello from NaviaBindingsSmokeTests"
    let sent = DidCommMessage(
      id: UUID().uuidString,
      msgType: "https://didcomm.org/basicmessage/2.0/message",
      body: #"{"content":"\#(content)"}"#,
      from: did,
      to: [did],
      createdTime: nil
    )
    // packDirect: packRouted would wrap the frame in a forward for the mediator.
    let frame = try await navia.packDirect(msg: sent, from: did, to: did)
    let received = try await navia.unpack(msg: frame)

    #expect(did.hasPrefix("did:peer:"))
    #expect(frame.contains("ciphertext"))
    #expect(!frame.contains(content), "the frame carries the body encrypted")

    #expect(received.id == sent.id)
    #expect(received.msgType == sent.msgType)
    #expect(received.body == sent.body)
    #expect(received.from == did)
    #expect(received.to == [did])
    // unpack returns a message only with its sender proven and its times current
    #expect(received.createdTime > 0)
    #expect(received.expiresTime > received.createdTime)

    // KeyValue down through insertBatch and up through getBatch, which skips a missing key.
    let items = [
      KeyValue(key: "alpha", value: "1", metadata: nil),
      KeyValue(key: "beta", value: #"{"b":2}"#, metadata: nil),
    ]
    try await navia.insertBatch(category: "smoke", items: items)
    let fetched = try await navia.getBatch(category: "smoke", keys: ["alpha", "missing", "beta"])
    #expect(fetched == items)

    // DidCommError up from the library: an empty category fails validation before the store.
    let error = await #expect(throws: DidCommError.self) {
      try await navia.get(category: "", name: "alpha")
    }
    let isValidationError = if case .ValidationError? = error { true } else { false }
    #expect(isValidationError, "expected a ValidationError, got \(String(describing: error))")
  }
}
