import Foundation
@preconcurrency import Navia
import NyxDomain
import NyxNetwork
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxNavia

/// `NaviaManager`'s conformance to the socket's ports (`NaviaManager+MediatorPorts.swift`): what a
/// closed Navia, a refused open, a cancellation and each of Navia's failures come back as. The
/// answer decides whether the socket ACKs a frame at once, counts it toward the cap, or leaves it
/// for redelivery uncounted.
///
/// nyx-android's `WebSocketManagerInboundPipelineTest`, `WebSocketManagerConnectionTest` and
/// `MediatorControlClientTest` throw the real `DidCommException` subclasses, `InternalException`
/// and `NaviaClosedException` through the mocked `NaviaManager`, so their class-based sort runs
/// under them. The socket's tests here feed it ready-made `MediatorUnpack` and `MediatorPack`
/// answers instead, so these cases run the sort on a real `NaviaManager`, over a fake instance
/// that throws the errors the bindings throw.
@Suite(.timeLimit(.minutes(1)))
struct NaviaManagerMediatorPortsTests {
  private static let frame = #"{"protected":"eyJ","ciphertext":"c"}"#
  private static let packedFrame = "packed-frame"

  /// A DID each failure's message quotes, which no failure's name may carry.
  private static let quotedDID = "did:peer:2.EzQuotedPeerDid"

  private static let message = NyxDomain.UnpackedMessage(
    id: "m-1", msgType: ManagerFixture.basicMessageType, body: "{}", from: quotedDID,
    to: [ManagerFixture.socketDID], createdTime: 1_700_000_000, expiresTime: 1_700_086_400)

  private let navia = PortsNavia()

  // MARK: - unpackIfOpen

  @Test("an unpack on the open Navia comes back as the frame's message")
  func unpacked() async throws {
    try await navia.manager.initialize()
    navia.answerUnpack { Self.message }

    #expect(try await navia.manager.unpackIfOpen(Self.frame) == .unpacked(Self.message))
    #expect(navia.unpackCalls == 1)
  }

  @Test(
    "Navia's unpacking error and its sender-not-proven verdict are faults of the frame, named by their case and never by their message"
  )
  func unpackingErrorIsAFrameFault() async throws {
    try await navia.manager.initialize()
    let failures: [(error: DidCommError, name: String)] = [
      (
        .UnpackingError(message: "Unpacking error: no key for \(Self.quotedDID)#key-2"),
        "UnpackingError"
      ),
      (.SenderNotProven(message: "no authcrypt layer proves \(Self.quotedDID)"), "SenderNotProven"),
    ]

    for failure in failures {
      navia.answerUnpack { throw failure.error }

      let outcome = try await navia.manager.unpackIfOpen(Self.frame)

      #expect(
        outcome
          == .failed(
            MediatorUnpackFailure(
              kind: .frameFault, name: failure.name, diagErr: Diag.naviaErr(failure.error))),
        "for \(failure.name)")
      #expect(!outcome.description.contains("did:"), "\(outcome)")
    }
  }

  @Test(
    "an expired or not-yet-valid verdict is the clock's, not a fault of the frame, named by its case"
  )
  func timeVerdictsAreTheClocks() async throws {
    try await navia.manager.initialize()
    let failures: [(error: DidCommError, name: String)] = [
      (.Expired(message: "expired at 1700000000 for \(Self.quotedDID)"), "Expired"),
      (.NotYetValid(message: "created at 1800000000 by \(Self.quotedDID)"), "NotYetValid"),
    ]

    for failure in failures {
      navia.answerUnpack { throw failure.error }

      let outcome = try await navia.manager.unpackIfOpen(Self.frame)

      #expect(
        outcome
          == .failed(
            MediatorUnpackFailure(
              kind: .timeVerdict, name: failure.name, diagErr: Diag.naviaErr(failure.error))),
        "for \(failure.name)")
      #expect(!outcome.description.contains("did:"), "\(outcome)")
    }
  }

  @Test(
    "every other failure of Navia's may clear on redelivery, each named by its case and never by its message"
  )
  func otherNaviaErrorsMayClear() async throws {
    try await navia.manager.initialize()
    let failures: [(error: DidCommError, name: String)] = [
      (.DatabaseError(message: "Database error: locked for \(Self.quotedDID)"), "DatabaseError"),
      (.ParsingError(message: "Parsing error: \(Self.quotedDID)"), "ParsingError"),
      (.DidGenerationError(message: "DID error: \(Self.quotedDID)"), "DidGenerationError"),
      (.PackingError(message: "Packing error: \(Self.quotedDID)"), "PackingError"),
      (.NotRoutable(message: "Not routable: \(Self.quotedDID)"), "NotRoutable"),
      (.ValidationError(message: "Validation error: \(Self.quotedDID)"), "ValidationError"),
      (.GeneralError(message: "General error: panicked at \(Self.quotedDID)"), "GeneralError"),
    ]

    for failure in failures {
      navia.answerUnpack { throw failure.error }

      let outcome = try await navia.manager.unpackIfOpen(Self.frame)

      #expect(
        outcome
          == .failed(
            MediatorUnpackFailure(
              kind: .other, name: failure.name, diagErr: Diag.naviaErr(failure.error))),
        "for \(failure.name)")
      #expect(!outcome.description.contains("did:"), "\(outcome)")
    }
    #expect(navia.unpackCalls == failures.count)
  }

  @Test(
    "a failure from outside Navia's error type and a UniFFI internal error may clear, each named by its type and never by its message"
  )
  func foreignFailuresMayClear() async throws {
    try await navia.manager.initialize()
    let failures: [(error: any Error, name: String)] = [
      (TestFailure("not DIDComm: \(Self.quotedDID)"), "TestFailure"),
      (Self.uniffiInternalError(), "UniffiInternalError"),
    ]

    for failure in failures {
      navia.answerUnpack { throw failure.error }

      let outcome = try await navia.manager.unpackIfOpen(Self.frame)

      #expect(
        outcome
          == .failed(
            MediatorUnpackFailure(
              kind: .other, name: failure.name, diagErr: Diag.naviaErr(failure.error))),
        "for \(failure.name)")
      #expect(!outcome.description.contains("did:"), "\(outcome)")
    }
  }

  @Test(
    "a frame that finds Navia closed behind the app lock is naviaClosed, with nothing unpacked and Navia not reopened"
  )
  func unpackOnAClosedNavia() async throws {
    // Given - Navia was open in the session, and the app lock closed it
    try await navia.manager.initialize()
    await navia.manager.close()
    navia.answerUnpack { Self.message }

    // When
    let outcome = try await navia.manager.unpackIfOpen(Self.frame)

    // Then - the key gate is still open, and still nothing reopened Navia
    #expect(outcome == .naviaClosed)
    #expect(navia.unpackCalls == 0)
    #expect(navia.constructions == 1)
    #expect(await !navia.manager.isInitialized())
  }

  @Test("a frame that finds Navia never opened is naviaClosed, with no instance built")
  func unpackOnANeverOpenedNavia() async throws {
    let outcome = try await navia.manager.unpackIfOpen(Self.frame)

    #expect(outcome == .naviaClosed)
    #expect(navia.constructions == 0)
    #expect(await !navia.manager.isInitialized())
  }

  @Test("a ring token or verifier asked of a never opened Navia is nil, with no instance built")
  func ringAuthorityOnANeverOpenedNavia() async throws {
    let token = try await navia.manager.ringToken(ownDid: "did:peer:2.a", peerDid: "did:peer:2.b")
    let verifier = try await navia.manager.ringVerifier(
      ownDid: "did:peer:2.a", peerDid: "did:peer:2.b")

    #expect(token == nil)
    #expect(verifier == nil)
    #expect(navia.constructions == 0)
  }

  @Test("a cancelled caller of an unpack gets CancellationError, and nothing is unpacked")
  func cancelledUnpack() async throws {
    try await navia.manager.initialize()
    navia.answerUnpack { Self.message }
    let manager = navia.manager

    let thrown = await Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return await failureOf { _ = try await manager.unpackIfOpen(Self.frame) }
    }.value

    #expect(thrown is CancellationError, "got \(String(describing: thrown))")
    #expect(navia.unpackCalls == 0)
  }

  @Test("an unpack whose caller is cancelled while Navia runs it throws CancellationError")
  func unpackCancelledInFlight() async throws {
    // Given - an unpack parked in Navia, which does not stop for a cancelled caller and then
    // unpacks the frame
    try await navia.manager.initialize()
    let gate = TestGate()
    navia.answerUnpack {
      await Task { try? await gate.wait() }.value
      return Self.message
    }
    let manager = navia.manager
    let caller = Task { try await manager.unpackIfOpen(Self.frame) }
    #expect(await waitUntil { navia.unpackCalls == 1 }, "the caller never reached Navia")

    // When
    caller.cancel()
    gate.open()
    let thrown = await failureOf { _ = try await caller.value }

    // Then - the cancellation, neither the message nor a failure to settle
    #expect(thrown is CancellationError, "got \(String(describing: thrown))")
  }

  @Test("a CancellationError the unpack raises itself is thrown, not settled as a failure")
  func unpackRaisingCancellation() async throws {
    try await navia.manager.initialize()
    navia.answerUnpack { throw CancellationError() }

    let thrown = await failureOf { _ = try await navia.manager.unpackIfOpen(Self.frame) }

    #expect(thrown is CancellationError, "got \(String(describing: thrown))")
  }

  // MARK: - pack

  @Test("a pack that may open Navia opens a closed one and packs")
  func packOpeningNavia() async throws {
    let outcome = try await navia.manager.packDirect(
      "{}", from: ManagerFixture.socketDID, to: ManagerFixture.mediatorDID, openNavia: true)

    #expect(outcome == .packed(Self.packedFrame))
    #expect(navia.constructions == 1)
    #expect(navia.packCalls == 1)
  }

  @Test("a pack that never opens Navia packs on the open one")
  func packOnTheOpenNavia() async throws {
    try await navia.manager.initialize()

    let outcome = try await navia.manager.packDirect(
      "{}", from: ManagerFixture.socketDID, to: ManagerFixture.mediatorDID, openNavia: false)

    #expect(outcome == .packed(Self.packedFrame))
    #expect(navia.packCalls == 1)
  }

  @Test(
    "a pack that may open Navia is naviaClosed when the key gate refuses the open, with no instance built"
  )
  func packWithTheKeyGateClosed() async throws {
    navia.keyGate.close()

    let outcome = try await navia.manager.packDirect(
      "{}", from: ManagerFixture.socketDID, to: ManagerFixture.mediatorDID, openNavia: true)

    #expect(outcome == .naviaClosed)
    #expect(navia.keyGate.refusalCount(.naviaOpen) == 1)
    #expect(navia.constructions == 0)
    #expect(navia.packCalls == 0)
  }

  @Test(
    "a pack that never opens Navia is naviaClosed on a closed Navia, with the key gate open and nothing reopened"
  )
  func packOnAClosedNavia() async throws {
    // A Navia never opened
    let neverOpened = try await navia.manager.packDirect(
      "{}", from: ManagerFixture.socketDID, to: ManagerFixture.mediatorDID, openNavia: false)

    #expect(neverOpened == .naviaClosed)
    #expect(navia.constructions == 0)

    // A Navia the app lock closed
    try await navia.manager.initialize()
    await navia.manager.close()
    let closed = try await navia.manager.packDirect(
      "{}", from: ManagerFixture.socketDID, to: ManagerFixture.mediatorDID, openNavia: false)

    #expect(closed == .naviaClosed)
    #expect(navia.constructions == 1)
    #expect(navia.packCalls == 0)
    #expect(await !navia.manager.isInitialized())
  }

  @Test("a failed pack throws Navia's error as it is, with or without opening Navia")
  func failedPack() async throws {
    let error = DidCommError.PackingError(message: "Packing error: unknown recipient")
    navia.answerPack { throw error }

    for openNavia in [true, false] {
      let thrown = await failureOf {
        _ = try await navia.manager.packDirect(
          "{}", from: ManagerFixture.socketDID, to: ManagerFixture.mediatorDID,
          openNavia: openNavia)
      }

      #expect(
        thrown as? DidCommError == error,
        "openNavia \(openNavia): got \(String(describing: thrown))")
    }
    #expect(navia.packCalls == 2)
  }

  @Test("a cancelled caller of a pack gets CancellationError, and nothing is packed")
  func cancelledPack() async throws {
    try await navia.manager.initialize()
    let manager = navia.manager

    let thrown = await Task {
      withUnsafeCurrentTask { $0?.cancel() }
      var thrown: [(any Error)?] = []
      for openNavia in [true, false] {
        thrown.append(
          await failureOf {
            _ = try await manager.packDirect(
              "{}", from: ManagerFixture.socketDID, to: ManagerFixture.mediatorDID,
              openNavia: openNavia)
          })
      }
      return thrown
    }.value

    #expect(thrown.count == 2)
    for error in thrown {
      #expect(error is CancellationError, "got \(String(describing: error))")
    }
    #expect(navia.packCalls == 0)
  }

  // MARK: - Helpers

  /// A real UniFFI internal error, the error type the bindings throw for a Rust panic or a buffer
  /// they cannot read, which they keep `fileprivate`: what lifting Navia's error from an empty
  /// buffer throws.
  private static func uniffiInternalError() -> any Error {
    var empty = (data: Data(), offset: Data.Index(0))
    do {
      _ = try FfiConverterTypeDidCommError.read(from: &empty)
    } catch {
      return error
    }
    preconditionFailure("an empty buffer lifted to a DidCommError")
  }
}

/// What `body` threw, or nil when it returned; `body` runs on the caller's actor.
private func failureOf(
  isolation: isolated (any Actor)? = #isolation,
  _ body: () async throws -> Void
) async -> (any Error)? {
  do {
    try await body()
    return nil
  } catch {
    return error
  }
}

/// A real `NaviaManager` on a `KeyGate` of its own, which starts open, over instances whose unpack
/// and pack answer what the test set: the manager's own `NaviaClosedError`, `KeyGateClosedError`
/// and `CancellationError` reach the adapter as they reach it in the app. It counts the instances
/// the manager built and the calls into their unpack and pack.
private final class PortsNavia: Sendable {
  typealias UnpackAnswer = @Sendable () async throws -> NyxDomain.UnpackedMessage
  typealias PackAnswer = @Sendable () async throws -> String

  private struct State: Sendable {
    var unpack: UnpackAnswer = { throw TestFailure("no unpack answer set") }
    var pack: PackAnswer = { "packed-frame" }
    var unpackCalls = 0
    var packCalls = 0
    var constructions = 0
  }

  let keyGate = KeyGate(log: RecordingLogSink().log(.keys))
  let manager: NaviaManager
  private let state: OSAllocatedUnfairLock<State>
  private let folder = TemporaryFolder("PortsNavia")

  init() {
    let state = OSAllocatedUnfairLock(initialState: State())
    self.state = state
    keyGate.load(.testKeys(naviaSeed: Array(repeating: 7, count: 32)))
    try? keyGate.open()
    manager = NaviaManager(
      keyGate: keyGate, mediatorOrigin: MediatorOriginConfig(origin: "https://mediator.example"),
      storage: NaviaStorage(directory: folder.url),
      makeInterface: { _ in
        state.withLock { $0.constructions += 1 }
        return ScriptedInterface(state: state)
      })
  }

  /// Runs `answer` in every later unpack.
  func answerUnpack(_ answer: @escaping UnpackAnswer) {
    state.withLock { $0.unpack = answer }
  }

  /// Runs `answer` in every later pack; until then a pack returns `packed-frame`.
  func answerPack(_ answer: @escaping PackAnswer) {
    state.withLock { $0.pack = answer }
  }

  /// How many instances the manager built.
  var constructions: Int { state.withLock { $0.constructions } }

  /// How many unpacks reached an instance.
  var unpackCalls: Int { state.withLock { $0.unpackCalls } }

  /// How many packs reached an instance.
  var packCalls: Int { state.withLock { $0.packCalls } }

  /// A Navia instance whose unpack and pack run the answers set on the harness.
  private final class ScriptedInterface: NaviaInterface {
    private let state: OSAllocatedUnfairLock<State>

    init(state: OSAllocatedUnfairLock<State>) {
      self.state = state
    }

    func open(path: String, seed: Data) async throws {}

    func generateDid(uri: String, routingKeys: [String]) async throws -> String { "" }

    func callToken(ownDid: String, peerDid: String) async throws -> Data { Data() }

    func callVerifier(ownDid: String, peerDid: String) async throws -> Data { Data() }

    func verifyDeviceList(blob: Data, expectedRoot: String) async throws -> VerifiedDevices {
      VerifiedDevices(version: 0, rootDid: expectedRoot, devices: [], tag: "")
    }

    func packDirect(_ message: OutgoingDIDCommMessage, from: String, to: String) async throws
      -> String
    {
      let answer = state.withLock { state in
        state.packCalls += 1
        return state.pack
      }
      return try await answer()
    }

    func packRouted(_ message: OutgoingDIDCommMessage, from: String, to: String) async throws
      -> NaviaPackedFrame
    {
      let answer = state.withLock { state in
        state.packCalls += 1
        return state.pack
      }
      return NaviaPackedFrame(
        frame: try await answer(), ackId: "forward-1",
        serviceEndpoint: "https://mediator.example/didcomm")
    }

    func unpack(_ packed: String) async throws -> NyxDomain.UnpackedMessage {
      let answer = state.withLock { state in
        state.unpackCalls += 1
        return state.unpack
      }
      return try await answer()
    }

    func insert(category: String, name: String, value: String) async throws {}

    func get(category: String, name: String) async throws -> String { "" }

    func update(category: String, name: String, value: String) async throws {}

    func remove(category: String, name: String) async throws {}

    func insertBatch(category: String, items: [(key: String, value: String)]) async throws {}

    func getBatch(category: String, keys: [String]) async throws -> [(
      key: String, value: String
    )] {
      []
    }

    func exportEntries(category: String) async throws -> [NaviaRawEntry] { [] }

    func importEntries(category: String, entries: [NaviaRawEntry]) async throws {}
  }
}
