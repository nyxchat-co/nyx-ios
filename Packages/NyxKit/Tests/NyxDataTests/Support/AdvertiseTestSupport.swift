import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxProtocol
import NyxTestSupport
import Testing
import os

/// The mediator end of the control plane as the advertise tests see it: Navia's pack of each
/// control frame (`MediatorFramePacking`) and the socket's write (`MediatorConnectionWriter`), which
/// keeps every control plaintext and ACKs each frame on `correlator` as it is written, as nyx-android
/// stubs `NaviaManager.packDirectIfOpen` and `WebSocketManager.sendOnConnection`. Each packed frame
/// names its plaintext's id, and the write ACKs the id of the frame it is handed, so advertises
/// written side by side are each answered by their own id.
final class FakeMediator: MediatorFramePacking, MediatorConnectionWriter {
  /// What every packed frame starts with; the plaintext's id follows it.
  static let packed = "packed-control:"

  private let correlator: ControlCorrelator
  private let frames = OSAllocatedUnfairLock(initialState: [JSONObject]())
  /// The answers kept back, oldest first, or nil while every frame is answered as it is written.
  private let unanswered = OSAllocatedUnfairLock<[(connectionID: Int, id: String)]?>(
    initialState: nil)

  init(correlator: ControlCorrelator) {
    self.correlator = correlator
  }

  /// Every control plaintext handed to Navia, in order.
  var plaintexts: [JSONObject] { frames.withLock { $0 } }

  /// Keeps back the answer to every frame written from now on, until `answerNext()`.
  func holdAnswers() {
    unanswered.withLock { $0 = [] }
  }

  /// ACKs the oldest frame whose answer is kept back.
  func answerNext() {
    let next = unanswered.withLock { held in
      held?.isEmpty == false ? held?.removeFirst() : nil
    }
    if let next { correlator.onAck(connectionID: next.connectionID, ids: [next.id]) }
  }

  func packDirect(_ plaintext: String, from: String, to: String, openNavia: Bool) async throws
    -> MediatorPack
  {
    guard let frame = try? JSONObject(parsing: plaintext) else { return .packed(Self.packed) }
    frames.withLock { $0.append(frame) }
    return .packed(Self.packed + frame.optString("id"))
  }

  func sendOnConnection(_ connectionID: Int, frame: String) async throws -> Bool {
    if frame.hasPrefix(Self.packed) {
      let id = String(frame.dropFirst(Self.packed.count))
      let held = unanswered.withLock { held in
        held?.append((connectionID, id))
        return held != nil
      }
      if !held { correlator.onAck(connectionID: connectionID, ids: [id]) }
    }
    return true
  }

  func probeAfterControlTimeout(_ connectionID: Int) {}
}

/// A control client over `correlator` that packs and writes through `mediator`, timing its waits on
/// `clock`, so no wait for an answer takes real time.
func controlClient(
  correlator: ControlCorrelator, mediator: FakeMediator, mediatorDID: String,
  clock: TestClock = TestClock()
) -> MediatorControlClient {
  MediatorControlClient(
    correlator: correlator, writer: { mediator }, packer: mediator,
    mediatorDidRepository: FakeMediatorDidRepository(), lockDeadlineCheck: FakeLockDeadlineCheck(),
    mediatorDID: mediatorDID, clock: clock)
}

/// An advertise's body without its `session`, which it expects to be `nonce`, member by member.
func attributes(
  of frame: JSONObject, nonce: String, sourceLocation: SourceLocation = #_sourceLocation
) -> [String: JSONValue] {
  let body = frame.optJSONObject("body")
  #expect(body?.optString("session") == nonce, sourceLocation: sourceLocation)
  var members: [String: JSONValue] = [:]
  for key in body?.keys ?? [] where key != "session" {
    members[key] = body?.opt(key)
  }
  return members
}

/// A `MediatorAdvertising` that records every advertise with its budget and answers as the test
/// scripts it, as Android's tests mock `MediatorAuthAdvertiser`.
final class FakeMediatorAdvertising: MediatorAdvertising {
  struct Advertise: Sendable, Equatable {
    let did: String
    let request: AdvertiseRequest
    let timeout: Duration
  }

  private let state = OSAllocatedUnfairLock(
    initialState: (
      advertises: [Advertise](), later: [String](), carries: [Bool](),
      answer: AppResult<Void>.success(()), failure: (any Error)?.none
    ))
  private let hook = OSAllocatedUnfairLock<(@Sendable (String) async -> Void)?>(initialState: nil)

  /// The advertises so far, oldest first.
  var advertises: [Advertise] { state.withLock { $0.advertises } }

  /// The DIDs handed to `advertiseLater(_:)`, oldest first.
  var advertisedLater: [String] { state.withLock { $0.later } }

  /// What `carriesAttributes()` answers, one value per call, then false.
  func carries(_ answers: Bool...) {
    state.withLock { $0.carries = answers }
  }

  /// What every advertise answers from now on.
  func answer(_ result: AppResult<Void>) {
    state.withLock { $0.answer = result }
  }

  /// Makes every advertise throw `error` from now on, as a cancelled caller's does.
  func fail(with error: any Error) {
    state.withLock { $0.failure = error }
  }

  func carriesAttributes() -> Bool {
    state.withLock { state in
      state.carries.isEmpty ? false : state.carries.removeFirst()
    }
  }

  /// Runs `body` with the DID of every advertise from now on, before the advertise answers: the
  /// moment a test checks what the caller has written so far.
  func onAdvertise(_ body: @escaping @Sendable (String) async -> Void) {
    hook.withLock { $0 = body }
  }

  func advertise(_ did: String, request: AdvertiseRequest, timeout: Duration) async throws
    -> AppResult<Void>
  {
    if let body = hook.withLock({ $0 }) { await body(did) }
    let outcome = state.withLock { state in
      state.advertises.append(Advertise(did: did, request: request, timeout: timeout))
      return (answer: state.answer, failure: state.failure)
    }
    if let failure = outcome.failure { throw failure }
    return outcome.answer
  }

  func advertiseLater(_ did: String) {
    state.withLock { $0.later.append(did) }
    laterHook.withLock { $0 }?(did)
  }

  func advertiseLater(inTurn dids: [String]) {
    state.withLock { $0.later.append(contentsOf: dids) }
  }

  private let laterHook = OSAllocatedUnfairLock<(@Sendable (String) -> Void)?>(initialState: nil)

  /// Runs `body` with the DID of each `advertiseLater(_:)` from now on, once it is recorded.
  func onAdvertiseLater(_ body: @escaping @Sendable (String) -> Void) {
    laterHook.withLock { $0 = body }
  }
}
