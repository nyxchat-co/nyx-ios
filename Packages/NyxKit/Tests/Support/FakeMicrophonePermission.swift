import NyxDesignSystem

/// A `MicrophonePermission` a test sets: the grant, what a request answers, and whether Settings
/// opens; requests and Settings openings are counted. The chat's mic and the in-app camera ask
/// through it.
@MainActor
public final class FakeMicrophonePermission: MicrophonePermission {
  public var isGranted: Bool
  public var answer: Bool
  public var opensSettings = true
  public private(set) var requests = 0
  public private(set) var settingsOpened = 0

  public init(isGranted: Bool, answer: Bool = false) {
    self.isGranted = isGranted
    self.answer = answer
  }

  public func request() async -> Bool {
    requests += 1
    return answer
  }

  public func openSettings() -> Bool {
    guard opensSettings else { return false }
    settingsOpened += 1
    return true
  }
}
