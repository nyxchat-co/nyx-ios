import NyxCallProtocol
import NyxDomain
import NyxTestSupport
import SwiftUI
import Testing

@testable import NyxAppCore

/// The camera and the second caller of the call screen, from one call to the next.
@MainActor
struct CallScreenControlsTests {
  @Test(
    "a waiting call that is answered, or rings as the first ends, shows with the camera off",
    arguments: [CallPhase.accepting, .ringing])
  func nextCallStartsWithoutTheCamera(phase: CallPhase) async {
    var (preparing, first, second) = (
      CallState.at(.preparing), CallState.at(.active), CallState.at(phase)
    )
    preparing.media = [.audio, .video]
    first.callID = "c1"
    first.isMuted = true
    first.waiting = WaitingCall(callID: "c2", peer: CallPeer.ana, media: [.audio])
    second.callID = "c2"
    second.direction = .incoming
    var controls: [[Bool]] = []
    let shown = await shownAfter(
      [preparing, first, second], afterEach: { controls.append([$0.isCameraOn, $0.state.isMuted]) })
    #expect(shown == [true, true, true])
    #expect(controls == [[true, false], [true, true], [false, false]])
  }

  @Test("a call back under the id of the call turned down shows the camera it sends")
  func callBackShowsItsCamera() async {
    var (declined, answering) = (CallState.at(.ended), CallState.at(.accepting))
    declined.callID = "c1"
    answering.callID = "c1"
    answering.direction = .incoming
    answering.media = [.audio, .video]
    answering.isCameraEnabled = true
    var cameras: [Bool] = []
    _ = await shownAfter([declined, answering], afterEach: { cameras.append($0.isCameraOn) })
    #expect(cameras == [false, true])
  }

  @Test(
    "a second caller shows beside a call that is on, and beside one that rings only when it is named",
    arguments: [
      (CallPhase.active, false, true), (.offered, false, true), (.ringing, true, true),
      (.ringing, false, false), (.unlocking, false, false),
    ])
  func secondCaller(phase: CallPhase, isNamed: Bool, shows: Bool) async {
    var state = CallState.at(phase)
    state.isNamed = isNamed
    state.waiting = WaitingCall(callID: "c2", peer: CallPeer.ana, media: [.audio])
    _ = await shownAfter(
      [state], afterEach: { #expect(($0.secondCaller != nil) == shows) })
  }

  @Test(
    "Hang up and the answer handle stay on a small screen beside a second caller, whatever the text size",
    arguments: [CallPhase.active, .ringing], [DynamicTypeSize.large, .accessibility5])
  func controlsBesideASecondCaller(phase: CallPhase, textSize: DynamicTypeSize) async {
    let phone = CGSize(width: 375, height: 667)
    func lowestRows(of state: CallState) async -> Int {
      var rows = 0
      _ = await shownAfter(
        [state],
        afterEach: { model in
          let screen = CallScreen(model: model, pin: { AnyView(EmptyView()) })
            .environment(\.dynamicTypeSize, textSize)
          let colour: UInt32 = phase == .active ? 0xE22B1F : 0x84D25D
          let snapshot = ViewSnapshot(screen, size: phone)
          rows = (400..<667).count {
            snapshot.count(near: colour, in: CGRect(x: 0, y: $0, width: 375, height: 1)) > 0
          }
        })
      return rows
    }
    var state = CallState.at(phase)
    state.isNamed = true
    state.direction = .incoming
    state.peer = CallPeer.ana
    state.waiting = WaitingCall(callID: "c3", peer: CallPeer.ana, media: [.audio])
    #expect(await lowestRows(of: state) >= 60)
  }

  @Test("a call after one that flipped to the back camera shows isFrontCamera == true")
  func nextCallStartsOnTheFrontCamera() async {
    let (stream, continuation) = AsyncStream<CallState>.makeStream()
    let model = CallScreenModel(calls: FakeCalls(stream: stream))
    let task = Task { await model.observe() }
    var first = CallState.at(.active)
    first.callID = "first"
    continuation.yield(first)
    while model.state.callID != "first" { await Task.yield() }
    model.isFrontCamera = false

    var second = CallState.at(.ringing)
    second.callID = "second"
    continuation.yield(second)
    while model.state.callID != "second" { await Task.yield() }

    #expect(model.isFrontCamera)
    continuation.finish()
    task.cancel()
  }

  @Test(
    "a call that comes in starts with the camera off, and one that glare made keeps it",
    arguments: [
      (CallPhase.ended, CallPhase.pendingUnlock, false), (.active, .ringing, false),
      (.offered, .accepting, true),
    ])
  func cameraOfTheNextCall(before: CallPhase, next: CallPhase, isOn: Bool) async {
    var (placed, first, second) = (
      CallState.at(.preparing), CallState.at(before), CallState.at(next)
    )
    placed.callID = "c1"
    placed.media = [.audio, .video]
    first.callID = "c1"
    second.callID = next == .pendingUnlock ? nil : "c2"
    second.direction = .incoming
    var cameras: [Bool] = []
    _ = await shownAfter(
      [placed, first, second], afterEach: { cameras.append($0.isCameraOn) })
    #expect(cameras == [true, true, isOn])
  }
}
