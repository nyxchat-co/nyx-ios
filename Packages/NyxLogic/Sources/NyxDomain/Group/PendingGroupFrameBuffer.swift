/// Where the chat and attachment handlers park a frame from a group member the roster does not
/// name yet, and where the roster handler has it handed back once it does: nyx-android's
/// `PendingGroupFrameBuffer`.
public protocol PendingGroupFrameBuffer: Sendable {
  /// Keeps `frame`, the handler's `message` as it arrived, when it is addressed to a group of
  /// ours, so the handler can return and the frame be ACKed without the message being lost. Any
  /// other frame is dropped, as before.
  func hold(frame: String, from: String, wireId: String) async throws

  /// Hands the kept frames of `groupId` whose sender is a member now back to the handlers, oldest
  /// first.
  func release(groupId: String) async throws
}
