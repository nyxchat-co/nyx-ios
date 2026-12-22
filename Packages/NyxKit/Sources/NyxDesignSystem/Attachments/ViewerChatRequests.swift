import Observation

/// What the attachment viewer asks the chat under it to do with a message once the viewer has closed.
public enum ViewerChatAction: Sendable, Hashable {
  case reply
  case show
}

public struct ViewerChatRequest: Sendable, Hashable {
  public var conversationId: String
  public var messageId: String
  public var action: ViewerChatAction

  public init(conversationId: String, messageId: String, action: ViewerChatAction) {
    self.conversationId = conversationId
    self.messageId = messageId
    self.action = action
  }
}

/// The one request on its way from the viewer to its chat; the chat takes it when it is back on
/// screen.
@MainActor
@Observable
public final class ViewerChatRequests {
  public private(set) var pending: ViewerChatRequest?

  public init() {}

  public func post(_ request: ViewerChatRequest) {
    pending = request
  }

  public func take(_ request: ViewerChatRequest) {
    if pending == request { pending = nil }
  }

  /// The chat's one attempt at `request`: it scrolls to the message, and a reply starts once the
  /// message is in the chat's window (`messageHeld`, polled for up to `wait`) and the composer
  /// can take one (`canReply`). The request is taken whatever happens, also when the chat leaves
  /// the screen meanwhile, so it never fires in a later visit.
  public func serve(
    _ request: ViewerChatRequest,
    jumpTo: (String) -> Void,
    messageHeld: () -> Bool,
    canReply: () -> Bool,
    startReply: (String) -> Void,
    wait: Duration = .seconds(3)
  ) async {
    defer { take(request) }
    jumpTo(request.messageId)
    guard request.action == .reply else { return }
    let deadline = ContinuousClock.now + wait
    while !messageHeld() {
      guard ContinuousClock.now < deadline,
        (try? await Task.sleep(for: .milliseconds(50))) != nil
      else { return }
    }
    if canReply() { startReply(request.messageId) }
  }
}
