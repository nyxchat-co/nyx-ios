import Foundation
import NyxCallProtocol

/// One remote participant as the room reports it.
public struct GroupCallPeerSnapshot: Sendable, Equatable {
  public let pid: String
  public let muted: Bool
  public let camera: Bool
  public let speaking: Bool
  /// The participant publishes its screen.
  public let screen: Bool

  public init(pid: String, muted: Bool, camera: Bool, speaking: Bool, screen: Bool = false) {
    self.pid = pid
    self.muted = muted
    self.camera = camera
    self.speaking = speaking
    self.screen = screen
  }
}

public enum GroupCallMediaEvent: Sendable, Equatable {
  case reconnecting
  /// Back in the room under the same pid; `present` are the participants it has now.
  case reconnected(present: [String])
  /// The room is gone. `failed` is true when we did not ask for it.
  case disconnected(failed: Bool)
  /// A participant that was in the room when we connected.
  case peerPresent(String)
  /// A participant that joined after us.
  case peerJoined(String)
  case peerLeft(String)
  /// The participants with their mute, camera and speaking state, after any of them changed.
  case peers([GroupCallPeerSnapshot])
  /// A data-channel message from `pid`.
  case data(from: String, payload: Data)
  /// A frame of `pid` cannot be opened: its key is missing or wrong.
  case keyFailed(String)
  /// The media path is not a TURN relay. Nothing is sent over it.
  case relayCheckFailed
}

extension GroupCallMediaEvent {
  /// The event as it is with none of `pids` in the room; nil when it is about one of them.
  func without(_ pids: Set<String>) -> Self? {
    switch self {
    case .reconnected(let present): .reconnected(present: present.filter { !pids.contains($0) })
    case .peers(let peers): .peers(peers.filter { !pids.contains($0.pid) })
    case .peerPresent(let pid), .peerJoined(let pid), .peerLeft(let pid), .keyFailed(let pid),
      .data(let pid, _):
      pids.contains(pid) ? nil : self
    case .reconnecting, .disconnected, .relayCheckFailed: self
    }
  }
}

/// The room behind a group call: the SFU connection with frame encryption, sender keys and the
/// data channel. `LiveKitGroupCallMedia` is the one implementation; the key manager's tests use a
/// recording one.
public protocol GroupCallMedia: Sendable {
  var events: AsyncStream<GroupCallMediaEvent> { get }

  /// Makes the key provider of the call `callId` for `pid`, so keys can be made and set before the
  /// room is connected. The ratchet salt is the call id.
  func prepare(callId: String, pid: String) async
  /// Connects with `grant`, relay-only, with the frame cryptor of `prepare`.
  func connect(grant: GroupCallJoinGrant) async throws
  func disconnect() async

  func setMicrophone(enabled: Bool) async
  func setCamera(enabled: Bool) async
  /// Moves our camera between the front and the back one.
  func flipCamera() async

  /// Sends `payload` to the participant `pid` only, reliably.
  func send(_ payload: Data, to pid: String) async throws

  /// Makes a fresh random key for index `index` and holds it, without encrypting with it yet, and
  /// returns it. `activateOwnKey` installs it.
  func makeOwnKey(at index: Int) async -> Data?
  /// The key that encrypts our frames at `index`, as the provider holds it now.
  func ownKey(at index: Int) async -> Data?
  /// The key made by `makeOwnKey` and not yet installed, nil when no switch is pending.
  func pendingOwnKey() async -> Data?
  /// Moves our key at the current index one step along its ratchet and returns the new material.
  func ratchetOwnKey() async -> (index: Int, key: Data)?
  /// Installs the held key at `index`, replacing the old one in place, and encrypts with it.
  func activateOwnKey(at index: Int) async
  func setKey(_ key: Data, of pid: String, at index: Int) async
  /// Overwrites every key index of `pid` with random bytes.
  func dropKeys(of pid: String) async
  /// The pids whose media may be received: only their frame-encrypted tracks are subscribed.
  func setProven(_ pids: Set<String>) async
}
