import NyxDomain
import Testing

@testable import NyxGroupCall

@Suite struct GroupCallMachineTests {
  typealias Machine = GroupCallMachine

  private func machine() -> Machine {
    Machine(
      callId: "c", groupId: "g", members: ["did:a": Machine.Member(name: "Ana")])
  }

  private func peer(_ pid: String, screen: Bool = false) -> GroupCallPeerSnapshot {
    GroupCallPeerSnapshot(
      pid: pid, muted: false, camera: false, speaking: false, screen: screen)
  }

  private func active() -> Machine {
    var m = machine()
    _ = m.handle(.join(camera: false))
    _ = m.handle(.grantReceived)
    _ = m.handle(.connected)
    return m
  }

  @Test func joiningReportsToCallKitAndAsksForAGrant() {
    var m = machine()
    #expect(m.handle(.join(camera: true)) == [.reportStarted, .requestGrant])
    #expect(m.state.phase == .joining)
    #expect(m.state.controls == GroupCallControls(muted: false, camera: true))
  }

  @Test func aGrantConnectsAndConnectedTurnsOnTheTracks() {
    var m = machine()
    _ = m.handle(.join(camera: true))
    #expect(m.handle(.grantReceived) == [.connect])
    #expect(m.handle(.connected) == [.setMicrophone(true), .setCamera(true)])
    #expect(m.state.phase == .active)
  }

  @Test func whatIsTurnedWhileConnectingIsWhatConnects() {
    var m = machine()
    _ = m.handle(.join(camera: true))
    #expect(m.handle(.setCamera(false)).isEmpty)
    #expect(m.handle(.setMuted(true)).isEmpty)
    _ = m.handle(.grantReceived)

    #expect(m.handle(.connected) == [.setMicrophone(false), .setCamera(false)])
  }

  @Test func anotherTryAsksForAPlaceAndForgetsWhoWasInTheRoomOfTheLast() {
    var m = machine()
    _ = m.handle(.join(camera: false))
    _ = m.handle(.peers([peer("pa")]))
    _ = m.handle(.proven(["pa": "did:a"]))

    #expect(m.handle(.tryAgain) == [.requestGrant])
    _ = m.handle(.connected)

    #expect(m.state.participants.isEmpty)
  }

  @Test func aPeerBecomesATileOnlyOnceItsPidIsProven() {
    var m = active()
    _ = m.handle(
      .peers([
        GroupCallPeerSnapshot(pid: "pa", muted: true, camera: false, speaking: false),
        GroupCallPeerSnapshot(pid: "px", muted: false, camera: true, speaking: true),
      ]))
    #expect(m.state.participants.isEmpty)

    _ = m.handle(.proven(["pa": "did:a"]))
    #expect(
      m.state.participants == [
        GroupCallParticipant(
          pid: "pa", memberDid: "did:a", name: "Ana", muted: true, camera: false,
          speaking: false)
      ])
  }

  @Test func aProofThatArrivesBeforeThePeerAndAPeerThatArrivesBeforeTheCallIsActiveAreBothShown() {
    var m = machine()
    _ = m.handle(.join(camera: false))
    _ = m.handle(.grantReceived)
    _ = m.handle(.peers([peer("pa")]))
    _ = m.handle(.proven(["pa": "did:a"]))
    #expect(m.state.participants.isEmpty)
    _ = m.handle(.connected)
    #expect(m.state.participants.map(\.pid) == ["pa"])
  }

  @Test func aRemovedMemberLeavesTheGridAndAMemberAddedDuringTheCallGetsItsName() {
    var m = active()
    _ = m.handle(.peers([peer("pa"), peer("pn")]))
    _ = m.handle(.proven(["pa": "did:a", "pn": "did:new"]))
    #expect(m.state.participants.map(\.name) == ["Ana", ""])

    _ = m.handle(.members(["did:new": Machine.Member(name: "Nia")]))
    #expect(m.state.participants.map(\.name) == ["", "Nia"])

    _ = m.handle(.proven(["pn": "did:new"]))
    #expect(m.state.participants.map(\.pid) == ["pn"])
  }

  @Test func theScreenOfTheProvenParticipantThatSharesIsShownLarge() {
    var m = active()
    _ = m.handle(.proven(["pa": "did:a", "pb": "did:b"]))
    func peers(_ sharing: Set<String>, _ pids: [String] = ["pa", "pb", "px"]) -> Machine.Event {
      .peers(pids.map { peer($0, screen: sharing.contains($0)) })
    }

    _ = m.handle(peers(["px"]))
    #expect(m.state.screenSharer == nil)

    _ = m.handle(peers(["pa"]))
    #expect(m.state.screenSharer == "pa")

    _ = m.handle(peers(["pa", "pb"]))
    #expect(m.state.screenSharer == "pb")

    _ = m.handle(peers(["pa", "pb"], ["pa", "px"]))
    #expect(m.state.screenSharer == "pa")

    _ = m.handle(peers(["pa", "px"]))
    #expect(m.state.screenSharer == "pa")

    _ = m.handle(peers([]))
    #expect(m.state.screenSharer == nil)
  }

  @Test func reconnectingAndBack() {
    var m = active()
    _ = m.handle(.reconnecting)
    #expect(m.state.phase == .reconnecting)
    _ = m.handle(.reconnected)
    #expect(m.state.phase == .active)
  }

  @Test func muteAndCameraDriveTheTracks() {
    var m = active()
    #expect(m.handle(.setMuted(true)) == [.setMicrophone(false)])
    #expect(m.handle(.setCamera(true)) == [.setCamera(true)])
    #expect(m.state.controls == GroupCallControls(muted: true, camera: true))
  }

  @Test func aCallHandedOverHasEndedButShowsAsConnectingAndKeepsWhatThePersonTurns() {
    var m = active()

    #expect(m.handle(.handOver) == [.disconnect, .reportEnded])
    #expect(m.handle(.setMuted(true)).isEmpty)
    #expect(m.handle(.setCamera(true)).isEmpty)

    #expect(m.state.phase == .ended)
    #expect(m.state.failure == .gone)
    #expect(m.shown.phase == .joining)
    #expect(m.shown.controls == GroupCallControls(muted: true, camera: true))
  }

  @Test func endingTable() {
    let rows: [(Machine.Event, GroupCallFailure?, [Machine.Effect])] = [
      (.hangUp, nil, [.disconnect, .reportEnded]),
      (.failed(.unavailable), .unavailable, [.disconnect, .reportEnded]),
      (.disconnected(failed: true), .connectionLost, [.reportEnded]),
      (.disconnected(failed: false), nil, [.reportEnded]),
    ]
    for (event, failure, effects) in rows {
      var m = active()
      #expect(m.handle(event) == effects)
      #expect(m.state.phase == .ended)
      #expect(m.state.failure == failure)
      #expect(m.state.participants.isEmpty)
    }
  }

  @Test func anEndedCallIgnoresEverything() {
    var m = active()
    _ = m.handle(.hangUp)
    #expect(m.handle(.connected).isEmpty)
    #expect(m.handle(.join(camera: false)).isEmpty)
  }
}
