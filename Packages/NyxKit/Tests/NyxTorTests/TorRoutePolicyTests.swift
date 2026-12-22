import Foundation
import NyxFixtures
import Testing

@testable import NyxTor

/// `TorRoutePolicy`: which routes a session tries, and what it remembers.
@Suite
struct TorRoutePolicyTests {
  private static let now: Int64 = 1_700_000_000_000
  private static let minute: Int64 = 60_000
  private static let lines = try! TorBridgeSetting.Webtunnel.parse(OnionFixtures.webtunnelLine)

  private static let ladders:
    [(TorBridgeChoice, Int64?, TorRoutePolicy.Trigger, [TorBridgeSetting])] = [
      // nothing learned: direct first
      (TorBridgeChoice(), nil, .wakeOnly, [.none, .snowflake]),
      // saved lines: the bridge alone, for every trigger and memory
      (TorBridgeChoice(webtunnel: lines), nil, .start, [.webtunnel(lines)]),
      (TorBridgeChoice(webtunnel: lines), nil, .coldStart, [.webtunnel(lines)]),
      (TorBridgeChoice(webtunnel: lines), now - minute, .coldStart, [.webtunnel(lines)]),
      (TorBridgeChoice(webtunnel: lines), now - 10 * minute, .networkChanged, [.webtunnel(lines)]),
      (TorBridgeChoice(webtunnel: lines), now - minute, .wakeOnly, [.webtunnel(lines)]),
      (TorBridgeChoice(webtunnel: lines), now - minute, .round, [.webtunnel(lines)]),
      // learned: the bridge first, except where direct is tried again
      (TorBridgeChoice(), now - minute, .start, [.snowflake, .none]),
      (TorBridgeChoice(), now - minute, .coldStart, [.none, .snowflake]),
      (TorBridgeChoice(), now - minute, .wakeOnly, [.snowflake, .none]),
      (TorBridgeChoice(), now - minute, .round, [.snowflake, .none]),
      // a network change tries direct again only 10 minutes after direct last failed
      (TorBridgeChoice(), now - 9 * minute, .networkChanged, [.snowflake, .none]),
      (TorBridgeChoice(), now - 10 * minute, .networkChanged, [.none, .snowflake]),
      // a clock set back
      (TorBridgeChoice(), now + 5 * minute, .networkChanged, [.none, .snowflake]),
    ]

  @Test("the ladder over the choice, the memory and the trigger", arguments: ladders)
  func ladder(
    choice: TorBridgeChoice, blockedAt: Int64?, trigger: TorRoutePolicy.Trigger,
    expected: [TorBridgeSetting]
  ) {
    let ladder = TorRoutePolicy.ladder(
      choice: choice, memory: blockedAt.map { TorBridgeMemory(blockedAt: $0) }, trigger: trigger,
      nowMs: Self.now)

    #expect(ladder == expected)
  }

  @Test(
    "a bridge that worked after a blocked direct is remembered, and a direct that worked forgets")
  func memoryAfterReady() {
    let learned = TorBridgeMemory(blockedAt: Self.now)
    func after(
      _ route: TorBridgeSetting, directFailed: Bool, memory: TorBridgeMemory? = nil
    ) -> TorBridgeMemory? {
      TorRoutePolicy.memoryAfterReady(
        route: route, choice: TorBridgeChoice(), directFailed: directFailed,
        memory: memory, nowMs: Self.now)
    }

    #expect(after(.snowflake, directFailed: true) == learned)
    #expect(after(.snowflake, directFailed: false) == nil)
    #expect(after(.none, directFailed: false, memory: learned) == nil)
  }

  @Test("a blocked direct refreshes a memory and writes none: a dead network teaches nothing")
  func memoryAfterDirectBlocked() {
    #expect(TorRoutePolicy.memoryAfterDirectBlocked(memory: nil, nowMs: Self.now) == nil)
    #expect(
      TorRoutePolicy.memoryAfterDirectBlocked(
        memory: TorBridgeMemory(blockedAt: 1), nowMs: Self.now)
        == TorBridgeMemory(blockedAt: Self.now))
  }
}
