import Foundation
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxOnion
import NyxProtocol
import NyxTestSupport
import NyxTor
import Testing
import os

@testable import NyxNavia
@testable import NyxWhistle

/// A list a test reads while the code under test appends to it from another task.
final class Recorded<Item: Sendable>: Sendable {
  private let items = OSAllocatedUnfairLock(initialState: [Item]())

  var values: [Item] { items.withLock { $0 } }

  func append(_ item: Item) { items.withLock { $0.append(item) } }
}

/// A socket a test plays the mediator's side of: it records what the link writes and yields what
/// the test pushes.
final class ScriptedSocket: WhistleSocket {
  let events: AsyncStream<WhistleSocketEvent>

  /// The `Date` of the upgrade response, as the mediator named it.
  let upgradeDate: Date?
  private let continuation: AsyncStream<WhistleSocketEvent>.Continuation
  private let state = OSAllocatedUnfairLock(initialState: State())

  private struct State {
    var sent: [String] = []
    var ended = false
    var closeCode: Int?
    var cancelled = false
    var pendingWrites: AsyncOneShot<Void>?
  }

  init(upgradeDate: Date? = ScriptedSockets.serverTime) {
    self.upgradeDate = upgradeDate
    (events, continuation) = AsyncStream.makeStream(of: WhistleSocketEvent.self)
  }

  /// The frames the link wrote, in order.
  var sent: [String] { state.withLock { $0.sent } }

  /// Whether the link closed or cancelled this socket.
  var isEnded: Bool { state.withLock { $0.ended } }

  func push(_ text: String) { continuation.yield(.text(text)) }

  /// The close code `drop(code:)` ended the socket with.
  var closeCode: Int? { state.withLock { $0.closeCode } }

  /// The mediator or the network ends the socket.
  func drop(code: Int? = nil) {
    state.withLock { $0.closeCode = code }
    continuation.yield(.closed)
    continuation.finish()
  }

  func send(_ text: String) -> Bool {
    state.withLock { state in
      if state.ended { return false }
      state.sent.append(text)
      return true
    }
  }

  /// Every `send` from now on stays unwritten until `releaseWrites()`, as in a socket whose queue
  /// the network has not drained.
  func holdWrites() { state.withLock { $0.pendingWrites = AsyncOneShot<Void>() } }

  func releaseWrites() { state.withLock { $0.pendingWrites }?.complete(()) }

  func written() async { _ = try? await state.withLock({ $0.pendingWrites })?.value() }

  func close() { end() }

  func cancel() { end() }

  private func end() {
    state.withLock { $0.ended = true }
    continuation.yield(.closed)
    continuation.finish()
  }
}

/// The only way a link reaches the network, scripted: it hands out `ScriptedSocket`s that already
/// hold the mediator's hello, or a failure.
final class ScriptedSockets: WhistleSocketFactory {
  struct Opened: Equatable, Sendable {
    let whistleDid: String
    let attempt: Int
  }

  private struct State {
    var opened: [Opened] = []
    var sockets: [ScriptedSocket] = []
    var released: [String] = []
    var failure: (any Error)?
    var hello: String? = ScriptedSockets.hello()
    var upgradeDate: Date? = ScriptedSockets.serverTime
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var opened: [Opened] { state.withLock { $0.opened } }
  var sockets: [ScriptedSocket] { state.withLock { $0.sockets } }
  var released: [String] { state.withLock { $0.released } }

  /// Every next open throws `error`.
  func fail(with error: (any Error)?) { state.withLock { $0.failure = error } }

  /// The hello every next socket holds; nil for a mediator that stays silent.
  func greet(with hello: String?) { state.withLock { $0.hello = hello } }

  /// The `Date` of every next socket's upgrade response; nil for a mediator that names none.
  func upgrade(at date: Date?) { state.withLock { $0.upgradeDate = date } }

  func open(whistleDid: String, attempt: Int) async throws -> any WhistleSocket {
    let (socket, failure) = state.withLock { state -> (ScriptedSocket, (any Error)?) in
      state.opened.append(Opened(whistleDid: whistleDid, attempt: attempt))
      if let failure = state.failure { return (ScriptedSocket(), failure) }
      let socket = ScriptedSocket(upgradeDate: state.upgradeDate)
      state.sockets.append(socket)
      if let hello = state.hello { socket.push(hello) }
      return (socket, nil)
    }
    if let failure { throw failure }
    return socket
  }

  func release(whistleDid: String) {
    state.withLock { $0.released.append(whistleDid) }
  }

  static let challenge = "AAAAAAAAAAAAAAAAAAAAAA"

  /// The `client` record every whistle and mailbox AUTH carries: fixed, so the mediator learns
  /// nothing of the phone and has no build to judge.
  static func expectClientRecord(_ body: JSONObject) {
    #expect(body.optJSONObject("client")?.optString("platform") == "android")
    #expect(body.optJSONObject("client")?.optLong("build") == 0)
    #expect(body.optJSONObject("client")?.count == 2)
  }

  /// The mediator's time at every upgrade, unless a test says another.
  static let serverTime = Date(timeIntervalSince1970: 1_700_000_000)

  static func hello(
    algorithm: String = "sha256", known: Int = 8, new: Int = 12, box: Int? = nil
  ) -> String {
    let price = box.map { #","bits_box":\#($0)"# } ?? ""
    return
      #"{"type":"\#(MediatorDirectFrame.typeHello)","challenge":"\#(challenge)","pow":{"alg":"\#(algorithm)","bits_known":\#(known),"bits_new":\#(new)\#(price)}}"#
  }
}

/// Navia as a link needs it: a frame "packs" to its own text, and a mediator frame "unpacks" from
/// the JSON a test wrote, so no key material is involved.
final class FakeWhistleNavia: WhistleNavia {
  /// What `ringVerifier` answers unless a test sets another.
  static let verifier = Data(repeating: 0xA5, count: 32)

  private struct State {
    var calls: [String] = []
    var established = false
    var packAs: String?
    var stamps: [UInt64] = []
    var kinds: Set<LinkKind> = []
    var carried: [LinkKind: Set<String>]?
    var verifier: Data? = FakeWhistleNavia.verifier
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var calls: [String] { state.withLock { $0.calls } }

  func setEstablished(_ value: Bool) { state.withLock { $0.established = value } }

  /// The `created_time` of every direct frame the link packed, in order.
  var stamps: [UInt64] { state.withLock { $0.stamps } }

  /// The kinds of link that packed or asked about an account.
  var kinds: Set<LinkKind> { state.withLock { $0.kinds } }

  /// Only these DIDs are accounts of each kind; with none given every DID is one of whatever kind
  /// is asked.
  func carry(whistle: Set<String>, mailbox: Set<String>) {
    state.withLock { $0.carried = [.whistle: whistle, .mailbox: mailbox] }
  }

  /// Every next routed pack claims to come from `whistleDid`, whatever the caller asked.
  func packRouted(as whistleDid: String?) { state.withLock { $0.packAs = whistleDid } }

  func packLinkDirectIfOpen(
    _ message: String, from: String, to: String, createdTime: UInt64, kind: LinkKind
  ) async throws -> WhistlePacked {
    state.withLock { state in
      state.calls.append("packDirect")
      state.stamps.append(createdTime)
      state.kinds.insert(kind)
    }
    return WhistlePacked(whistleDid: from, text: message, ackId: nil)
  }

  func unpackMessageIfOpen(_ packedMessage: String) async throws -> NyxDomain.UnpackedMessage {
    state.withLock { $0.calls.append("unpack") }
    let frame = try JSONObject(parsing: packedMessage)
    let recipients = frame.optJSONArray("to")
    return NyxDomain.UnpackedMessage(
      id: frame.optString("id"), msgType: frame.optString("type"),
      body: frame.optJSONObject("body")?.serialized() ?? "", from: frame.optString("from"),
      to: (0..<(recipients?.count ?? 0)).map { recipients?.optString($0) ?? "" },
      createdTime: 0, expiresTime: 0)
  }

  /// The verifier every `ringVerifier` answers; nil is a closed Navia.
  func setRingVerifier(_ verifier: Data?) { state.withLock { $0.verifier = verifier } }

  func ringVerifier(ownDid: String, peerDid: String) async throws -> Data? {
    state.withLock { $0.verifier }
  }

  func linkEstablished(_ did: String, kind: LinkKind) async throws -> Bool {
    state.withLock { $0.established }
  }

  func setLinkEstablished(_ did: String, kind: LinkKind, established: Bool) async throws {
    state.withLock { state in
      state.calls.append("established:\(established)")
      state.established = established
    }
  }

  func packLinkRouted(_ message: String, from: String, to: String, kind: LinkKind) async throws
    -> WhistlePacked
  {
    try pack(message, from: from, to: to, kind: kind)
  }

  func packLinkRoutedIfOpen(_ message: String, from: String, to: String, kind: LinkKind)
    async throws -> WhistlePacked
  {
    try pack(message, from: from, to: to, kind: kind)
  }

  func isLinkDidIfOpen(_ did: String, kind: LinkKind) async throws -> Bool {
    state.withLock { $0.carried.map { $0[kind]?.contains(did) ?? false } ?? true }
  }

  func packLinkRotation(_ message: String, from oldDid: String, via mailboxDid: String, to: String)
    async throws -> WhistlePacked
  {
    try pack(message, from: mailboxDid, kind: .mailbox)
  }

  func isLinkDid(_ did: String, kind: LinkKind) async throws -> Bool {
    try await isLinkDidIfOpen(did, kind: kind)
  }

  private func pack(_ message: String, from: String, to: String? = nil, kind: LinkKind) throws
    -> WhistlePacked
  {
    let packAs = state.withLock { state -> String? in
      state.calls.append("packRouted")
      state.kinds.insert(kind)
      return state.packAs
    }
    let id = try JSONObject(parsing: message).optString("id")
    return WhistlePacked(
      whistleDid: packAs ?? from, text: message, ackId: id, destination: to)
  }
}

/// The inbound pipeline, recording what a link hands it.
final class FakeDeliveries: InboundDeliveries {
  struct Offer: Sendable {
    let frame: String
    let origin: any InboundOrigin
  }

  private let offers = Recorded<Offer>()

  var offered: [Offer] { offers.values }

  func offer(_ frame: String, origin: any InboundOrigin) -> Bool {
    offers.append(Offer(frame: frame, origin: origin))
    return true
  }
}

/// Tor as the links see it: a status a test moves, and a log of what they asked of it.
final class FakeWhistleTor: WhistleTor {
  private struct State {
    var status: TorStatus
    var calls: [String] = []
    var started: [TorBridgeChoice] = []
    var listeners: [AsyncStream<TorStatus>.Continuation] = []
  }

  private let state: OSAllocatedUnfairLock<State>

  init(status: TorStatus) {
    state = OSAllocatedUnfairLock(initialState: State(status: status))
  }

  var status: TorStatus { state.withLock { $0.status } }
  var calls: [String] { state.withLock { $0.calls } }
  /// The bridge settings each `start` was given.
  var started: [TorBridgeChoice] { state.withLock { $0.started } }

  func set(_ status: TorStatus) {
    let listeners = state.withLock { state in
      state.status = status
      return state.listeners
    }
    for listener in listeners { listener.yield(status) }
  }

  func statusUpdates() -> AsyncStream<TorStatus> {
    let (stream, continuation) = AsyncStream.makeStream(of: TorStatus.self)
    let current = state.withLock { state in
      state.listeners.append(continuation)
      return state.status
    }
    continuation.yield(current)
    return stream
  }

  func start(choice: @Sendable () async throws -> TorBridgeChoice, hold: TorHold?) async throws
    -> TorStatus
  {
    let choice = try await choice()
    return state.withLock { state in
      if let hold { state.calls.append("hold:\(hold)") }
      state.calls.append("start")
      state.started.append(choice)
      return state.status
    }
  }

  func setDormant(_ dormant: Bool) async {
    state.withLock { $0.calls.append("dormant:\(dormant)") }
  }

  func stop() async {
    state.withLock { $0.calls.append("stop") }
  }

  func release(_ hold: TorHold) async {
    state.withLock { $0.calls.append("release:\(hold)") }
  }
}

/// The app's visibility, moved by a test. Events wait in the streams until the links read them.
final class FakeVisibility: WhistleVisibility {
  let starts: AsyncStream<Void>
  let stops: AsyncStream<Void>
  private let startSink: AsyncStream<Void>.Continuation
  private let stopSink: AsyncStream<Void>.Continuation
  private let visible: OSAllocatedUnfairLock<Bool>

  init(visible: Bool) {
    self.visible = OSAllocatedUnfairLock(initialState: visible)
    (starts, startSink) = AsyncStream.makeStream(of: Void.self)
    (stops, stopSink) = AsyncStream.makeStream(of: Void.self)
  }

  func isVisible() -> Bool { visible.withLock { $0 } }

  func foreground() {
    visible.withLock { $0 = true }
    startSink.yield()
  }

  func background() {
    visible.withLock { $0 = false }
    stopSink.yield()
  }
}
