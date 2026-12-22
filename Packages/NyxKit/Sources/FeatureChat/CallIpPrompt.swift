import NyxCallProtocol
import NyxDomain
import Observation

/// A call tapped whose media leaves Tor, waiting for the person to accept, for this call only, that it
/// shows their IP address to the Nyx call server.
@MainActor
@Observable
public final class CallIpPrompt {
  public struct PendingCall: Equatable, Sendable {
    let conversationID: String
    let media: Set<CallMedia>
  }

  public private(set) var pending: PendingCall?

  public init() {}

  public func ask(conversationID: String, media: Set<CallMedia>) {
    pending = PendingCall(conversationID: conversationID, media: media)
  }

  public func cancel() { pending = nil }

  public func confirm(calls: any CallsFacade) async {
    guard let call = pending else { return }
    pending = nil
    await calls.start(conversationID: call.conversationID, media: call.media, warned: true)
  }
}
