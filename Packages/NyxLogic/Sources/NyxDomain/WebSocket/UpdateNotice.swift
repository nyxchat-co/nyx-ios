import NyxProtocol

/// What the app shows while the mediator no longer takes this build's messages
/// (`WebSocketRepository.updateRequired`): the full-screen "Update Nyx to keep sending", which the user
/// can dismiss to read, and the hold on sending that stays until the mediator stops asking.
///
/// Reading, receiving and ACKing carry on whatever this says; sends queued meanwhile are held by
/// the outbox and never dropped (`RetryFailedMessagesUseCase`).
public struct UpdateNotice: Sendable, Equatable {
  /// What the mediator asks for, or nil when it asks for nothing.
  public private(set) var required: UpdateRequired?

  /// The user left the full screen for the read-only app. Cleared when the mediator stops asking,
  /// so a later ask shows the screen again.
  public private(set) var isFullScreenDismissed = false

  public init() {}

  /// The full-screen update screen shows: an update is asked for and the user has not dismissed
  /// it.
  public var showsFullScreen: Bool { required != nil && !isFullScreenDismissed }

  /// The user is in the read-only app: an update is asked for and the full screen was dismissed.
  public var isReadOnly: Bool { required != nil && isFullScreenDismissed }

  /// Composers are off and a send is held: an update is asked for, dismissed or not.
  public var holdsSending: Bool { required != nil }

  /// Takes the mediator's current state. The same ask again, or a newer build asked for, does not
  /// bring back a screen the user dismissed.
  public mutating func apply(_ required: UpdateRequired?) {
    if required == nil { isFullScreenDismissed = false }
    self.required = required
  }

  /// "Read only for now": leaves the full screen. Nothing to dismiss while no update is asked
  /// for.
  public mutating func dismissFullScreen() {
    if required != nil { isFullScreenDismissed = true }
  }
}
