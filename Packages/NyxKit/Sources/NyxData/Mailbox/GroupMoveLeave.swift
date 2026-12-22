import Foundation

/// A DID a leave goes from, and how long after the leave it may be sent, in milliseconds.
public struct GroupLeaveRoute: Equatable, Sendable {
  public let did: String
  public let delay: Int64

  public init(did: String, delay: Int64 = 0) {
    self.did = did
    self.delay = delay
  }
}

/// What a group that is moving onto a mailbox changes for the code that works on its leave and on
/// the frames addressed to us.
public protocol GroupMoveLeave: Sendable {
  /// Both DIDs of our own move of `groupId` while it is under way or was just made (the old one,
  /// the new one), else none.
  func ownMoveEnds(groupId: String) async -> [String]

  /// Brings the new DID's link up before a leave from `groupId` picks the DIDs it goes from; does
  /// nothing for a group that is not moving.
  func beforeLeave(groupId: String) async

  /// For each of `recipients`, the DIDs of ours the leave to them is sent from. A group that is not
  /// moving answers an empty map and every leave goes from `ourDid`. A group that is moving has
  /// two: a member who has a session on the new DID knows us only by it; one who has none may not
  /// have applied the move, so they get the leave from the old DID too, and from the new one when
  /// their session appears.
  func leaveRoutes(groupId: String, ourDid: String, recipients: [String]) async
    -> [String: [GroupLeaveRoute]]
}

/// A move of ours from `oldDid` to the mailbox `newDid`.
public struct ChatMove: Equatable, Sendable {
  public let oldDid: String
  public let newDid: String

  public init(oldDid: String, newDid: String) {
    self.oldDid = oldDid
    self.newDid = newDid
  }
}

/// Our own move of a direct chat that the contact has not answered yet, as the receiving half of a
/// `did-rebind` needs to see it.
public protocol ChatMoves: Sendable {
  /// Runs `body` while no move of ours starts, so what it reads of our moves still holds when it
  /// acts on them.
  func holdingMoves(_ body: @Sendable () async throws -> Void) async throws

  /// Our move of `conversationId` whose rebind went out and has no answer yet, or nil when there is
  /// none.
  func unanswered(conversationId: String) async -> ChatMove?

  /// Gives up our unanswered move of `conversationId`: the chat stays on its DID and moves again
  /// later. Called inside `holdingMoves`.
  func giveUp(conversationId: String) async
}

/// No move of ours, for a phone that moves no chat.
public struct NoChatMoves: ChatMoves {
  public init() {}
  public func holdingMoves(_ body: @Sendable () async throws -> Void) async throws {
    try await body()
  }
  public func unanswered(conversationId: String) async -> ChatMove? { nil }
  public func giveUp(conversationId: String) async {}
}
