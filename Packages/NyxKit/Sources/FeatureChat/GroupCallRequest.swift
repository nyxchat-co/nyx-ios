import NyxDomain
import NyxL10n

/// What the person asked of a group's call buttons, kept while the IP warning is up.
enum GroupCallRequest: Equatable {
  case start(video: Bool)
  case join(callId: String, from: GroupCallOrigin)

  var isJoin: Bool { if case .join = self { true } else { false } }
}

/// What a group chat's menu offers for calls: nothing, or the voice and video entries, which join
/// the call that is on instead of starting one, so a group never gets a second call
/// while one is on.
enum GroupCallHeader: Equatable {
  case hidden
  case call
  case join(callId: String)

  static func of(offered: Bool, blocked: Bool, joinable: GroupCall?) -> GroupCallHeader {
    if blocked { return .hidden }
    if let joinable { return .join(callId: joinable.callId) }
    return offered ? .call : .hidden
  }
}

public enum GroupCallText {
  /// The alert text for a group call that did not start or did not go on.
  public static func failure(_ failure: GroupCallFailure) -> String {
    switch failure {
    case .gone: L10n.string(.gcallErrorGone)
    case .needsSubscription: L10n.string(.gcallErrorNeedsSubscription)
    case .rateLimited: L10n.string(.gcallErrorRateLimited)
    case .busy: L10n.string(.gcallErrorBusy)
    case .unavailable: L10n.string(.gcallErrorUnavailable)
    case .relayRequired: L10n.string(.groupCallRelayRequired)
    case .connectionLost: L10n.string(.groupCallConnectionLost)
    case .mainDeviceOnly: L10n.string(.gcallMainDeviceOnly)
    case .notReady: L10n.string(.gcallNotReadyHere)
    }
  }
}
