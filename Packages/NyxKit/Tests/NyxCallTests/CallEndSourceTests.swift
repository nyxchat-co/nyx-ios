import AVFoundation
import CallKit
import NyxDomain
import Testing
import os

@testable import NyxCall

/// Who ended a call the system says has ended: only an end that cannot be anything but the
/// person's own counts as theirs.
@Suite(.timeLimit(.minutes(1)))
struct CallEndSourceTests {
  private static func facts(
    otherCallSeen: Bool = false, ringAgeMs: Int64? = 2_000,
    outputs: [AVAudioSession.Port] = [.builtInReceiver], watch: Bool = false
  ) -> CallEndFacts {
    CallEndFacts(
      otherCallSeen: otherCallSeen, ringAgeMs: ringAgeMs, outputs: outputs,
      watchMayBePaired: watch)
  }

  @Test("tells the person's own end from an accessory's and the system's")
  func source() {
    let table: [(String, CallEndFacts, CallSystemEndSource)] = [
      ("the earpiece", Self.facts(), .person),
      ("the loudspeaker", Self.facts(outputs: [.builtInSpeaker]), .person),
      ("another call seen", Self.facts(otherCallSeen: true), .system),
      ("another call seen, early", Self.facts(otherCallSeen: true, ringAgeMs: 100), .system),
      ("a ring that just began", Self.facts(ringAgeMs: 1_999), .unattributed),
      ("another call and a car", Self.facts(otherCallSeen: true, outputs: [.carAudio]), .system),
      ("a car", Self.facts(outputs: [.carAudio]), .unattributed),
      ("a headset", Self.facts(outputs: [.bluetoothHFP]), .unattributed),
      ("buds", Self.facts(outputs: [.bluetoothA2DP]), .unattributed),
      ("a wired headset", Self.facts(outputs: [.headphones]), .unattributed),
      (
        "a second output", Self.facts(outputs: [.builtInSpeaker, .bluetoothLE]), .unattributed
      ),
      ("no output to read", Self.facts(outputs: []), .unattributed),
      ("a watch", Self.facts(watch: true), .unattributed),
      ("a call this process did not report", Self.facts(ringAgeMs: nil), .unattributed),
    ]
    for (name, facts, source) in table {
      #expect(facts.source == source, "\(name)")
    }
  }

  @Test(
    "yields an end with who made it, from what was read when the ring was reported",
    arguments: [(1_000, CallSystemEndSource.unattributed), (5_000, .person)])
  func endAction(after: Int, source: CallSystemEndSource) async {
    let rung = Rung()
    let uuid = UUID()
    rung.ring(uuid)

    #expect(await rung.end(uuid, after: after) == source)
  }

  /// When another call shows against a ring, and is gone before the Decline.
  enum Seen: CaseIterable {
    case atTheReport, asItRings, onceTheReportCompletes
  }

  @Test("another call seen at any time during a ring stays seen", arguments: Seen.allCases)
  func otherCallIsSticky(seen: Seen) async {
    let rung = Rung(holdsReports: seen == .onceTheReportCompletes)
    let (uuid, cellular) = (UUID(), UUID())
    if seen == .atTheReport { rung.calls.set([PhoneCall(uuid: cellular, hasEnded: false)]) }
    rung.ring(uuid)
    switch seen {
    case .atTheReport: break
    case .asItRings:
      // Seen late, and only as a change: the list of a process that has just started is empty
      rung.calls.change(PhoneCall(uuid: cellular, hasEnded: false))
      rung.calls.change(PhoneCall(uuid: cellular, hasEnded: true))
    case .onceTheReportCompletes:
      rung.calls.set([PhoneCall(uuid: cellular, hasEnded: false)])
      rung.provider.complete()
    }
    rung.calls.set([])

    #expect(await rung.end(uuid, after: 5_000) == .system)
  }

  /// How the Nyx call before a ring still shows on the phone.
  enum Before: CaseIterable {
    case endedJustNow, stillOn, placedByUs
  }

  @Test("Nyx's own calls, ended ones too, are never another call", arguments: Before.allCases)
  func ownCalls(before: Before) async {
    let rung = Rung()
    let (first, second) = (UUID(), UUID())
    if before == .placedByUs {
      await rung.system.reportOutgoingStarted(uuid: first, hasVideo: false)
    } else {
      rung.ring(first)
    }
    let ended = before == .endedJustNow
    if ended { await rung.system.reportEnded(uuid: first, reason: .remoteEnded) }
    rung.calls.set([PhoneCall(uuid: first, hasEnded: ended)])
    rung.ring(second)
    rung.calls.change(PhoneCall(uuid: first, hasEnded: ended))
    rung.calls.change(PhoneCall(uuid: second, hasEnded: false))

    #expect(await rung.end(second, after: 5_000) == .person)
  }

  @Test("a report the system refused leaves nothing behind", arguments: [true, false])
  func refusedReport(fromPush: Bool) async {
    let rung = Rung(refuses: true)
    let uuid = UUID()
    if fromPush {
      rung.ring(uuid)
    } else {
      try? await rung.system.reportIncoming(uuid: uuid, hasVideo: false)
    }

    // Its age is not known any more, as that of a call never reported
    #expect(await rung.end(uuid, after: 5_000) == .unattributed)
  }
}

/// A `CallKitSystem` over doubles: the phone's calls, the provider and the clock are the test's.
private struct Rung {
  let calls = FakePhoneCalls()
  let provider: RingProvider
  let system: CallKitSystem
  private let clock = ManualMs()

  init(holdsReports: Bool = false, refuses: Bool = false) {
    let provider = RingProvider(configuration: CallKitSystem.configuration())
    provider.holds = holdsReports
    provider.refuses = refuses
    self.provider = provider
    system = CallKitSystem(
      provider: provider, controller: AcceptingCallController(), watchMayBePaired: { false },
      outputs: { [.builtInReceiver] }, calls: calls, nowMs: { [clock] in clock.now })
  }

  func ring(_ uuid: UUID) {
    system.reportIncomingNow(uuid: uuid, opensApp: false) { _ in }
  }

  /// Who the system says ended `uuid`, `after` milliseconds from now.
  func end(_ uuid: UUID, after: Int) async -> CallSystemEndSource? {
    clock.advance(Int64(after))
    system.provider(provider, perform: CXEndCallAction(call: uuid))
    var events = system.events.makeAsyncIterator()
    while let event = await events.next() {
      if case .end(uuid, let source) = event { return source }
    }
    return nil
  }
}

/// The phone's calls as a test tells them.
final class FakePhoneCalls: PhoneCalls {
  private let state = OSAllocatedUnfairLock(
    initialState: (calls: [PhoneCall](), onChange: (@Sendable (PhoneCall) -> Void)?.none))

  var current: [PhoneCall] { state.withLock { $0.calls } }

  func observe(_ onChange: @escaping @Sendable (PhoneCall) -> Void) {
    state.withLock { $0.onChange = onChange }
  }

  /// What the phone lists, with no word to the observer.
  func set(_ calls: [PhoneCall]) { state.withLock { $0.calls = calls } }

  /// What the observer is told.
  func change(_ call: PhoneCall) { state.withLock { $0.onChange }?(call) }
}

/// CallKit's side of the reports: it takes them, refuses them, or holds its answer.
final class RingProvider: CXProvider {
  private let state = OSAllocatedUnfairLock(
    initialState: (
      holds: false, refuses: false, reported: [UUID](),
      held: [@Sendable ((any Error)?) -> Void]()
    ))

  var holds: Bool {
    get { state.withLock { $0.holds } }
    set { state.withLock { $0.holds = newValue } }
  }
  var refuses: Bool {
    get { state.withLock { $0.refuses } }
    set { state.withLock { $0.refuses = newValue } }
  }
  var reported: [UUID] { state.withLock { $0.reported } }

  func complete() {
    let held = state.withLock { state in
      defer { state.held = [] }
      return state.held
    }
    for completion in held { completion(nil) }
  }

  override func reportNewIncomingCall(
    with UUID: UUID, update: CXCallUpdate, completion: @escaping @Sendable ((any Error)?) -> Void
  ) {
    let answer: (any Error)?? = state.withLock { state in
      state.reported.append(UUID)
      if state.holds {
        state.held.append(completion)
        return .none
      }
      return .some(state.refuses ? CXErrorCodeIncomingCallError(.unentitled) : nil)
    }
    if let answer { completion(answer) }
  }
  override func setDelegate(_ delegate: (any CXProviderDelegate)?, queue: DispatchQueue?) {}
  override func reportCall(with UUID: UUID, updated update: CXCallUpdate) {}
  override func reportCall(with UUID: UUID, endedAt: Date?, reason: CXCallEndedReason) {}
}

/// CallKit's side of the app's requests.
final class AcceptingCallController: CXCallController {
  override func request(
    _ transaction: CXTransaction, completion: @escaping @Sendable ((any Error)?) -> Void
  ) {
    completion(nil)
  }
}

private final class ManualMs: Sendable {
  private let value = OSAllocatedUnfairLock(initialState: Int64(10_000))
  var now: Int64 { value.withLock { $0 } }
  func advance(_ ms: Int64) { value.withLock { $0 += ms } }
}
