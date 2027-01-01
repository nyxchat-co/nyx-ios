import NyxCallProtocol
import NyxDomain
import NyxL10n
import NyxTestSupport
import Testing
import ViewInspector

@testable import NyxAppCore

/// The two call buttons of a row of the call log.
@MainActor
struct CallLogButtonsTests {
  struct Tap: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let logged: Set<CallMedia>
    let button: L10nKey
    let started: Set<CallMedia>
    var asks = false
  }

  @Test(
    "each button starts its own kind, whatever the logged call was, after the IP question where there is one",
    arguments: [
      Tap(
        testDescription: "the handset of a video call", logged: [.audio, .video],
        button: .callVoiceCall, started: [.audio]),
      Tap(
        testDescription: "the camera of a voice call", logged: [.audio],
        button: .callVideoCall, started: [.audio, .video]),
      Tap(
        testDescription: "the handset behind the IP question", logged: [.audio, .video],
        button: .callVoiceCall, started: [.audio], asks: true),
      Tap(
        testDescription: "the camera behind the IP question", logged: [.audio],
        button: .callVideoCall, started: [.audio, .video], asks: true),
    ])
  func eachButtonStartsItsKind(_ tap: Tap) async throws {
    var calls = RecordingCalls()
    calls.availability = tap.asks ? .ipWarning : .available
    calls.log = [Self.row(media: tap.logged)]
    let viewModel = CallsViewModel(calls: calls)
    await viewModel.observe()

    try button(tap.button, in: CallsScreen(viewModel: viewModel)).tap()
    while viewModel.runningJobCount > 0 { await Task.yield() }
    if tap.asks {
      #expect(await calls.started.isEmpty)
      viewModel.confirmIpCall()
      while viewModel.runningJobCount > 0 { await Task.yield() }
    }

    #expect(await calls.started == [StartedCall(media: tap.started, warned: tap.asks)])
  }

  @Test("a row has no call button while calls are being picked")
  func noButtonsWhileSelecting() async {
    var calls = RecordingCalls()
    calls.log = [Self.row(media: [.audio])]
    let viewModel = CallsViewModel(calls: calls)
    await viewModel.observe()

    viewModel.toggle(calls.log[0])

    for label in [L10nKey.callVoiceCall, .callVideoCall] {
      #expect(throws: (any Error).self) {
        try button(label, in: CallsScreen(viewModel: viewModel))
      }
    }
  }

  @Test("the end of a row that has no buttons takes the row's tap", arguments: [false, true])
  func theEndOfARowWithNoButtons(isSelecting: Bool) async throws {
    var calls = RecordingCalls()
    calls.log = [Self.row(media: [.audio], isCallable: isSelecting)]
    let viewModel = CallsViewModel(calls: calls)
    await viewModel.observe()
    var opened: [String] = []
    let screen = CallsScreen(viewModel: viewModel, onOpenCallInfo: { opened.append($0) })
    if isSelecting { viewModel.toggle(calls.log[0]) }

    try screen.inspect().find(viewWithAccessibilityIdentifier: "call_row_end").callOnTapGesture()

    #expect(opened == (isSelecting ? [] : ["c"]))
    #expect(viewModel.selection.ids.isEmpty)
  }

  @Test("the outcome of a call has room for a second line")
  func outcomeOnTwoLines() async throws {
    var calls = RecordingCalls()
    calls.log = [Self.row(media: [.audio])]
    let viewModel = CallsViewModel(calls: calls)
    await viewModel.observe()
    let outcome = CallsScreen.outcomeText(calls.log[0].entry)

    let line = try CallsScreen(viewModel: viewModel).inspect().find(text: outcome)

    #expect(try line.lineLimit() == 2)
  }

  @Test("a row of a chat not set up on this linked device cannot be called back")
  func noCallBackWhileNotSetUp() async {
    let rows = CallsService.withoutCalls(
      AsyncStream {
        $0.yield([Self.row(media: [.audio])])
        $0.finish()
      }, in: StubChatSetups(["c"]).observeNotReady())

    var last: [CallLogRow] = []
    for await next in rows { last = next }

    #expect(last.map(\.isCallable) == [false])
  }

  private static func row(media: Set<CallMedia>, isCallable: Bool = true) -> CallLogRow {
    CallLogRow(
      entry: CallLogEntry(
        callID: "call", conversationID: "c", direction: .incoming, media: media,
        outcome: .answered, createdAt: 0, connectedAt: nil, endedAt: nil),
      displayName: "Ana", isCallable: isCallable)
  }

  private func button(_ label: L10nKey, in screen: CallsScreen) throws -> InspectableView<
    ViewType.Button
  > {
    try screen.inspect().find(ViewType.Button.self) { button in
      (try? button.labelView().find(viewWithAccessibilityLabel: L10n.string(label))) != nil
    }
  }
}
