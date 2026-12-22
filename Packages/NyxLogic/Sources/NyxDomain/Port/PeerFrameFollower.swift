/// Something that goes out only behind a frame the user's own action wrote to a peer: the
/// mediator is not told what a frame is, and it wakes the peer's phone for any frame to a DID that
/// accepts wakes, so an automatic frame (a `delivered` receipt) never travels alone
/// (`docs/protocols/push.md`, "Advertise attributes and hints").
public protocol PeerFrameFollower: Sendable {
  /// A frame the user's action wrote went to `peerDid` and the mediator took it. Returns at once;
  /// whatever is owed to that peer goes out behind it.
  func frameWent(to peerDid: String)
}

/// Several followers, told of each frame in turn.
public struct PeerFrameFollowers: PeerFrameFollower {
  private let followers: [any PeerFrameFollower]

  public init(_ followers: [any PeerFrameFollower]) {
    self.followers = followers
  }

  public func frameWent(to peerDid: String) {
    for follower in followers { follower.frameWent(to: peerDid) }
  }
}
