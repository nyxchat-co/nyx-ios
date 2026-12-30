import Foundation
import NyxDomain

/// The state of one group call as a value: events in, effects out, so every transition is a table
/// row in the tests. `GroupCallManager` feeds it from the room and the screen and carries out the
/// effects. A participant is shown, and its screen share taken, only once its pid is proven: a
/// message of it opened in the ratchet session of the member its tag names.
struct GroupCallMachine: Sendable {
  struct Member: Sendable, Equatable {
    let name: String
  }

  enum Event: Sendable, Equatable {
    case join(camera: Bool)
    case grantReceived
    /// The place asked for came to nothing and its room is closed: another one is asked for.
    case tryAgain
    case failed(GroupCallFailure)
    case connected
    case reconnecting
    case reconnected
    case disconnected(failed: Bool)
    case peers([GroupCallPeerSnapshot])
    /// The proven pids with the member each belongs to, after any of them changed.
    case proven([String: String])
    /// The members of the group with the name to show, after any of them changed.
    case members([String: Member])
    case hangUp
    case setMuted(Bool)
    case setCamera(Bool)
    /// The call is left for another that takes its place under the same system call: it ends as
    /// one whose room is gone, while `shown` reads as connecting.
    case handOver
  }

  enum Effect: Sendable, Equatable {
    case requestGrant
    case connect
    case setMicrophone(Bool)
    case setCamera(Bool)
    case disconnect
    case reportStarted
    case reportEnded
  }

  private(set) var state: GroupCallState
  /// What the screen shows between this call and the one that takes its place: connecting, with
  /// the mute and the camera for the call to come.
  private(set) var handover: GroupCallState?
  var shown: GroupCallState { handover ?? state }
  private var members: [String: Member]
  private var proven: [String: String] = [:]
  private var peers: [GroupCallPeerSnapshot] = []
  /// The participants that share a screen, the one that started last at the end.
  private var sharers: [String] = []

  init(callId: String, groupId: String, members: [String: Member]) {
    state = GroupCallState(callId: callId, groupId: groupId)
    self.members = members
  }

  mutating func handle(_ event: Event) -> [Effect] {
    switch (state.phase, event) {
    case (.idle, .join(let camera)):
      state.phase = .joining
      state.controls = GroupCallControls(muted: false, camera: camera)
      return [.reportStarted, .requestGrant]
    case (.joining, .grantReceived):
      return [.connect]
    case (.joining, .tryAgain):
      peers = []
      proven = [:]
      return [.requestGrant]
    case (.joining, .connected):
      state.phase = .active
      refresh()
      return [.setMicrophone(!state.controls.muted), .setCamera(state.controls.camera)]
    case (.active, .reconnecting):
      state.phase = .reconnecting
      return []
    case (.reconnecting, .reconnected):
      state.phase = .active
      return []
    case (.joining, .peers(let peers)), (.active, .peers(let peers)),
      (.reconnecting, .peers(let peers)):
      self.peers = peers
      refresh()
      return []
    case (.joining, .proven(let proven)), (.active, .proven(let proven)),
      (.reconnecting, .proven(let proven)):
      self.proven = proven
      refresh()
      return []
    case (.joining, .members(let members)), (.active, .members(let members)),
      (.reconnecting, .members(let members)):
      self.members = members
      refresh()
      return []
    case (.joining, .setMuted(let muted)):
      state.controls.muted = muted
      return []
    case (.joining, .setCamera(let on)):
      state.controls.camera = on
      return []
    case (.active, .setMuted(let muted)), (.reconnecting, .setMuted(let muted)):
      state.controls.muted = muted
      return [.setMicrophone(!muted)]
    case (.active, .setCamera(let on)), (.reconnecting, .setCamera(let on)):
      state.controls.camera = on
      return [.setCamera(on)]
    case (.joining, .failed(let failure)), (.active, .failed(let failure)),
      (.reconnecting, .failed(let failure)):
      return finish(failure: failure)
    case (.active, .disconnected(let failed)), (.reconnecting, .disconnected(let failed)),
      (.joining, .disconnected(let failed)):
      return finish(failure: failed ? .connectionLost : nil, disconnect: false)
    case (.joining, .hangUp), (.active, .hangUp), (.reconnecting, .hangUp):
      return finish(failure: nil)
    case (.active, .handOver):
      var connecting = state
      connecting.phase = .joining
      handover = connecting
      return finish(failure: .gone)
    case (.ended, .setMuted(let muted)):
      handover?.controls.muted = muted
      return []
    case (.ended, .setCamera(let on)):
      handover?.controls.camera = on
      return []
    default:
      return []
    }
  }

  private mutating func finish(failure: GroupCallFailure?, disconnect: Bool = true) -> [Effect] {
    state.phase = .ended
    state.failure = failure
    state.participants = []
    sharers = []
    state.screenSharer = nil
    return (disconnect ? [.disconnect] : []) + [.reportEnded]
  }

  private mutating func refresh() {
    guard state.phase == .active || state.phase == .reconnecting else { return }
    let shown = peers.filter { proven[$0.pid] != nil }
    state.participants = shown.compactMap(participant)
    let sharing = shown.filter(\.screen).map(\.pid)
    sharers = sharers.filter(sharing.contains) + sharing.filter { !sharers.contains($0) }
    state.screenSharer = sharers.last
  }

  private func participant(_ peer: GroupCallPeerSnapshot) -> GroupCallParticipant? {
    guard let did = proven[peer.pid] else { return nil }
    let member = members[did]
    return GroupCallParticipant(
      pid: peer.pid, memberDid: did, name: member?.name ?? "",
      muted: peer.muted, camera: peer.camera, speaking: peer.speaking)
  }
}
