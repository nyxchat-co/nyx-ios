import Foundation
import NyxDomain
import NyxPushCore
import Testing

@testable import NyxCall

private actor FakeReporter: RingReporter {
  var reported: [UUID] = []
  var ended: [UUID] = []
  nonisolated func reportNow(
    uuid: UUID, opensApp: Bool, completion: @escaping @Sendable (Bool) -> Void
  ) {
    Task {
      await self.record(uuid)
      completion(true)
    }
  }
  private func record(_ uuid: UUID) { reported.append(uuid) }
  func end(uuid: UUID) async { ended.append(uuid) }
}

private actor Rings {
  var count = 0
  var tokens: [DismissToken?] = []
  func add() { count += 1 }
  func add(_ token: DismissToken?) { tokens.append(token) }
}

/// Refuses every call, as a Focus does.
private struct RefusingReporter: RingReporter {
  func reportNow(
    uuid: UUID, opensApp: Bool, completion: @escaping @Sendable (Bool) -> Void
  ) {
    completion(false)
  }
  func end(uuid: UUID) async {}
}

@Suite struct RingPushHandlerTests {
  @Test(arguments: [
    (RingVerdict.ring(id: "a0a1a2a3a4a5a6a7"), 1, 0), (.cancelled, 0, 1), (.notARing, 0, 1),
    (.unreadable, 0, 1),
  ])
  func reportsEveryPushBeforeDeciding(verdict: RingVerdict, rings: Int, ends: Int) async {
    let reporter = FakeReporter()
    let seen = Rings()
    let handler = RingPushHandler(
      reporter: reporter, verdict: { _ in verdict },
      onRing: { _, _, _, _, _ in
        await seen.add()
        return true
      })
    await withCheckedContinuation { continuation in
      handler.handle(payload: [:], ageMs: 0) { continuation.resume() }
    }
    #expect(await reporter.reported.count == 1)
    #expect(await seen.count == rings)
    #expect(await reporter.ended.count == ends)
  }

  @Test("hands the ring its dismiss token, and wipes that of a ring the system refused to show")
  func dismissToken() async throws {
    let seen = Rings()
    let token = try #require(DismissToken([UInt8](repeating: 7, count: 16)))
    let refused = try #require(DismissToken([UInt8](repeating: 8, count: 16)))
    for (reporter, handed) in [
      (FakeReporter() as any RingReporter, token), (RefusingReporter(), refused),
    ] {
      let handler = RingPushHandler(
        reporter: reporter, verdict: { _ in .ring(id: nil, dismiss: handed) },
        onRing: { _, _, _, dismiss, _ in
          await seen.add(dismiss)
          return true
        })
      await withCheckedContinuation { continuation in
        handler.handle(payload: [:], ageMs: 0) { continuation.resume() }
      }
    }

    #expect(await seen.tokens == [token])
    #expect(!token.isWiped)
    #expect(refused.isWiped)
  }
}
