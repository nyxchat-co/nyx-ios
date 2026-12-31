import Foundation
import NyxDomain
import NyxPushCore

/// What the PushKit delegate needs from CallKit, so the rule "every VoIP push is reported before
/// the callback returns" is testable without PushKit.
public protocol RingReporter: Sendable {
  /// Reports an incoming call under `uuid`, generic, without suspending: the report is made
  /// before this returns. With `opensApp` the system brings the app forward for its Answer.
  /// `completion` runs with whether CallKit accepted it.
  func reportNow(uuid: UUID, opensApp: Bool, completion: @escaping @Sendable (Bool) -> Void)
  /// Ends a call that was reported only to satisfy PushKit.
  func end(uuid: UUID) async
}

/// Decides what a VoIP push means (`docs/protocols/calls.md`). iOS kills an app that receives a
/// VoIP push and does not report a call to CallKit before the delegate returns, so every push is
/// reported first, ring or not; a push that is not a readable ring, that rings a cancelled one, or
/// that arrives during another call, is then ended at once, with no ring and no notification.
public struct RingPushHandler: Sendable {
  private let reporter: any RingReporter
  private let verdict: @Sendable ([String: String]) -> RingVerdict
  private let opensApp: @Sendable () -> Bool
  private let onRing:
    @Sendable (
      _ uuid: UUID, _ ageMs: Int64?, _ id: String?, _ dismiss: DismissToken?, _ opensApp: Bool
    ) async -> Bool

  /// `opensApp` says whether an Answer made now needs the app in front. `onRing` returns false when
  /// the controller did not take the call.
  public init(
    reporter: any RingReporter, opensApp: @escaping @Sendable () -> Bool = { false },
    verdict: @escaping @Sendable ([String: String]) -> RingVerdict,
    onRing: @escaping @Sendable (UUID, Int64?, String?, DismissToken?, Bool) async -> Bool
  ) {
    self.reporter = reporter
    self.opensApp = opensApp
    self.verdict = verdict
    self.onRing = onRing
  }

  /// Reports the push's call before it returns; `completion` runs once the push is settled.
  public func handle(
    payload: [String: String], ageMs: Int64?, completion: @escaping @Sendable () -> Void
  ) {
    let uuid = UUID()
    let verdict = verdict(payload)
    let opensApp = opensApp()
    let reporter = reporter
    let onRing = onRing
    reporter.reportNow(uuid: uuid, opensApp: opensApp) { reported in
      guard reported else {
        if case .ring(_, let dismiss) = verdict { dismiss?.wipe() }
        completion()
        return
      }
      Task {
        var kept = false
        if case .ring(let id, let dismiss) = verdict {
          kept = await onRing(uuid, ageMs, id, dismiss, opensApp)
        }
        if !kept { await reporter.end(uuid: uuid) }
        completion()
      }
    }
  }
}
