import AVFoundation
import CallKit
import Testing
import os

@testable import NyxCall

/// Who ended a call the system says has ended: only an end that cannot be anything but the
/// person's own counts as theirs.
@Suite struct CallEndSourceTests {
  private static func facts(
    otherCallOn: Bool = false, ringAgeMs: Int64? = 2_000,
    outputs: [AVAudioSession.Port] = [.builtInReceiver], watch: Bool = false
  ) -> CallEndFacts {
    CallEndFacts(
      otherCallOn: otherCallOn, ringAgeMs: ringAgeMs, outputs: outputs, watchMayBePaired: watch)
  }

  @Test("tells the person's own end from an accessory's and the system's")
  func source() {
    let table: [(String, CallEndFacts, CallSystemEndSource)] = [
      ("the earpiece", Self.facts(), .person),
      ("the loudspeaker", Self.facts(outputs: [.builtInSpeaker]), .person),
      ("another call on", Self.facts(otherCallOn: true), .system),
      ("a ring that just began", Self.facts(ringAgeMs: 1_999), .system),
      ("another call on and a car", Self.facts(otherCallOn: true, outputs: [.carAudio]), .system),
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
    arguments: [(1_000, CallSystemEndSource.system), (5_000, .person)])
  func endAction(after: Int, source: CallSystemEndSource) async throws {
    let clock = ManualMs()
    let provider = CXProvider(configuration: CallKitSystem.configuration())
    let system = CallKitSystem(
      provider: provider, watchMayBePaired: { false }, outputs: { [.builtInReceiver] },
      nowMs: { clock.now })
    var events = system.events.makeAsyncIterator()
    let uuid = UUID()
    system.reportIncomingNow(uuid: uuid, opensApp: false) { _ in }
    clock.advance(Int64(after))

    system.provider(provider, perform: CXEndCallAction(call: uuid))

    #expect(await events.next() == .end(uuid, source))
    provider.invalidate()
  }
}

private final class ManualMs: Sendable {
  private let value = OSAllocatedUnfairLock(initialState: Int64(10_000))
  var now: Int64 { value.withLock { $0 } }
  func advance(_ ms: Int64) { value.withLock { $0 += ms } }
}
