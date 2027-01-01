import Foundation
import NyxCall
import NyxData
import NyxDomain
import NyxGroupCall
import NyxProtocol

@testable import NyxAppCore

extension GroupRings.Ports {
  /// A phone with nothing behind the rings: no generic ring, no call in the session, an unmuted
  /// group of three, and a system that takes every report. A test gives what it looks at.
  static func fake(
    takeRing:
      @escaping @Sendable (String?, Bool) async -> CallController.GenericRing? = { _, _ in nil },
    ringOutcome: @escaping @Sendable (String) async -> RingOutcome? = { _ in nil },
    readRing: @escaping @Sendable (String) async -> Void = { _ in },
    call: @escaping @Sendable (String) async -> GroupCall? = { _ in nil },
    queueSteps: @escaping @Sendable () -> Int? = { 1 },
    muted: Bool = false,
    ourDid: String = "did:peer:2.EzUs",
    held: Bool = false,
    rootOf: @escaping @Sendable (String) async -> String = { $0 },
    inOneToOneCall: @escaping @Sendable () async -> Bool = { false },
    inGroupCall: @escaping @Sendable () async -> Bool = { false },
    isLocked: @escaping @Sendable () -> Bool = { false },
    isSessionOpen: @escaping @Sendable () -> Bool = { true },
    report: @escaping @Sendable (UUID, Bool) async -> Bool = { _, _ in true },
    show: @escaping @Sendable (UUID, Bool) async -> Void = { _, _ in },
    answerSystem: @escaping @Sendable (UUID) async -> Void = { _ in },
    end: @escaping @Sendable (UUID, CallSystemEndReason) async -> Void = { _, _ in },
    waits: @escaping @Sendable (String, UUID, Bool, Bool) async -> Void = { _, _, _, _ in },
    waitIsOver: @escaping @Sendable (UUID) async -> Void = { _ in },
    answered: @escaping @Sendable (String, UUID?) async -> Void = { _, _ in },
    failed: @escaping @Sendable (GroupCallFailure) -> Void = { _ in },
    notify: @escaping @Sendable (NotificationKind) -> Void = { _ in },
    clearStray: @escaping @Sendable () async -> Void = {},
    peek: @escaping @Sendable (GroupCall) async -> GroupCallPeek = { _ in GroupCallPeek(count: nil)
    },
    holdRoute: @escaping @Sendable (GroupCall) async -> Void = { _ in },
    releaseRoute: @escaping @Sendable (GroupCall) async -> Void = { _ in },
    holdSession: @escaping @Sendable (Bool) -> Void = { _ in },
    monotonicMs: @escaping @Sendable () -> Int64 = { 0 },
    nowMs: @escaping @Sendable () -> Int64 = { 100_000 },
    watchPeriodMs: @escaping @Sendable () -> Int64 = { 60_000 },
    notifyMissed: (@Sendable (String) -> Void)? = nil,
    withdrawMissed: @escaping @Sendable (String) -> Void = { _ in },
    tell: @escaping @Sendable (CallHandledBody, String, Int64) async -> Void = { _, _, _ in }
  ) -> GroupRings.Ports {
    GroupRings.Ports(
      takeRing: takeRing, ringOutcome: ringOutcome, readRing: readRing, call: call,
      queueSteps: queueSteps, chat: { _ in (muted, 3) }, ourDid: { _ in ourDid },
      firstWriteHeld: { _ in held }, rootOf: rootOf,
      groupName: { _ in "Family" }, inOneToOneCall: inOneToOneCall, inGroupCall: inGroupCall,
      isLocked: isLocked, isSessionOpen: isSessionOpen, report: report, show: show,
      answerSystem: answerSystem, end: end,
      waits: waits,
      waitIsOver: waitIsOver, answered: answered, failed: failed, callEnded: { _ in },
      notify: notify, clearStray: clearStray,
      // A test that reads the kinds posted sees a missed group call among them
      notifyMissed: notifyMissed ?? { _ in notify(.missedGroupCall) },
      withdrawMissed: withdrawMissed, tell: tell, peek: peek, holdRoute: holdRoute,
      releaseRoute: releaseRoute, holdSession: holdSession, monotonicMs: monotonicMs,
      nowMs: nowMs, watchPeriodMs: watchPeriodMs, busyWaitMs: 5)
  }
}

extension GroupRings {
  /// The in-app offer as it is now.
  var currentOffer: GroupCallRingModel.Offer? {
    get async { await offers().first { _ in true } ?? nil }
  }

  /// Returns once the in-app offer is up, or gone.
  func untilOffer(isUp: Bool) async {
    for await offer in offers() where (offer != nil) == isUp { return }
  }
}
