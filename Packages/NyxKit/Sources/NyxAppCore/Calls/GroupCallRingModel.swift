import Foundation
import NyxDomain
import Observation

/// What the app shows of a group ring, which `GroupRings` owns: the offer with Join and Not now,
/// and the IP question of Medium and Maximum, for an answer of either ring.
@MainActor
@Observable
public final class GroupCallRingModel {
  public struct Offer: Equatable, Sendable {
    public let callId: String
    public let groupName: String
  }

  public private(set) var offer: Offer?
  /// The answered call the IP warning of Medium and Maximum is open for, if any. A parked session
  /// keeps the answer, and the question waits for its return.
  public var ipWarningCallId: String? {
    guard !isLocked, let answered, answered.asks else { return nil }
    return answered.callId
  }
  private var answered: AnsweredGroupRing?
  private var isLocked = false

  private let rings: GroupRings
  private let answers: GroupCallAnswer
  // Each `observe()` makes its own stream: one ends for good with the view task that read it
  private let locks: @Sendable () -> AsyncStream<SessionLock>

  init(
    rings: GroupRings, answers: GroupCallAnswer,
    locks: @escaping @Sendable () -> AsyncStream<SessionLock> = { AsyncStream { $0.finish() } }
  ) {
    self.rings = rings
    self.answers = answers
    self.locks = locks
  }

  public func observe() async {
    async let locks: Void = observeLocks()
    async let answers: Void = observeAnswers()
    for await next in await rings.offers() { offer = next }
    await locks
    await answers
  }

  private func observeLocks() async {
    for await lock in locks() { isLocked = lock != .open }
  }

  private func observeAnswers() async {
    for await next in await answers.observe() { answered = next }
  }

  /// Joins the offered call. Under Medium and Maximum the join first asks for the IP warning
  /// (`ipWarningCallId`) and goes on with `confirmIpWarning(of:)`.
  public func join() async {
    if let offer { await rings.join(offer.callId) }
  }

  /// The person accepted the IP warning that was shown for `callId`, and for no other call.
  public func confirmIpWarning(of callId: String) async {
    await answers.confirm(callId: callId)
  }

  public func cancelIpWarning() async { await answers.decline() }

  public func dismiss() {
    guard let callId = offer?.callId else { return }
    Task { [rings] in await rings.dismiss(callId) }
  }
}
