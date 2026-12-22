/// How far behind the mediator's thresholds this build is, strongest first.
public enum UpdateLevel: Sendable, Hashable {
  /// `min` is above the build: the mediator no longer takes this build's forwards or delivers to it.
  case required
  /// `recommended` is above the build: a security update the user is told about at every start.
  case urgent
  /// `latest` is above the build: a newer version exists.
  case available
  case none

  /// The level of `build` against the thresholds of its platform; 0 reads as "none asked".
  public static func of(build: Int64, min: Int64, recommended: Int64, latest: Int64) -> UpdateLevel
  {
    if min > build { return .required }
    if recommended > build { return .urgent }
    if latest > build { return .available }
    return .none
  }
}

/// A newer build the mediator names while it still takes this one: the notice under the chat list.
public struct SoftUpdate: Sendable, Hashable {
  /// An urgent update cannot be dismissed for good; an available one can, per version.
  public let isUrgent: Bool

  /// The newest build the notice is about: what a dismissal is remembered against.
  public let build: Int64

  public init(isUrgent: Bool, build: Int64) {
    self.isUrgent = isUrgent
    self.build = build
  }

  /// The notice `session` asks of a client running `buildNumber`, or nil for none, or while the
  /// update is required, which has its own screen.
  public init?(session: MediatorSession, buildNumber: Int64) {
    let level = UpdateLevel.of(
      build: buildNumber, min: session.minClient, recommended: session.recommendedClient,
      latest: session.latestClient)
    switch level {
    case .urgent:
      self.init(isUrgent: true, build: max(session.recommendedClient, session.latestClient))
    case .available: self.init(isUrgent: false, build: session.latestClient)
    case .required, .none: return nil
    }
  }
}
