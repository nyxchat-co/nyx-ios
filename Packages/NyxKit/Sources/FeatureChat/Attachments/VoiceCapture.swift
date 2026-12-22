/// Where the composer's voice recording is: held under a finger, locked hands-free, or paused
/// while locked.
public enum VoiceCapture: Sendable, Hashable {
  case idle
  case held
  case locked
  case paused

  /// What `event` leaves this as; an event that does not apply here leaves it as it is.
  public func after(_ event: VoiceEvent) -> VoiceCapture {
    switch event {
    case .press: self == .idle ? .held : self
    case .lock: self == .held ? .locked : self
    case .pause: self == .locked ? .paused : self
    case .resume: self == .paused ? .locked : self
    case .end: .idle
    }
  }

  /// Whether the recording goes on without a finger: the composer shows its bar.
  var isLocked: Bool { self == .locked || self == .paused }
}

public enum VoiceEvent: Sendable, Hashable {
  case press
  case lock
  case pause
  case resume
  /// The note was kept, sent or deleted, or the recording was taken away.
  case end
}
