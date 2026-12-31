import FeatureChat
import Foundation
import NyxCallProtocol
import NyxDomain
import NyxTestSupport
import SwiftUI
import Testing

@testable import NyxAppCore

/// What the call info screen shows of a contact's calls, and the picking of rows in the Calls tab.
struct CallInfoLogTests {
  private static let utc = TimeZone(secondsFromGMT: 0) ?? .gmt
  private static let now = Date(timeIntervalSince1970: 1_764_936_000)  // 2025-12-05 12:00 UTC

  private static func entry(
    _ id: String, at created: Date, connected: Int64? = nil, ended: Int64? = nil
  ) -> CallLogEntry {
    CallLogEntry(
      callID: id, conversationID: "c1", direction: .incoming, media: [.audio], outcome: .answered,
      createdAt: Int64(created.timeIntervalSince1970 * 1_000), connectedAt: connected,
      endedAt: ended)
  }

  @Test("calls group under Today, Yesterday and their dates, newest first")
  func daysGroupRuns() {
    let hour: TimeInterval = 3_600
    let entries = [
      Self.entry("a", at: Self.now.addingTimeInterval(-hour)),
      Self.entry("b", at: Self.now.addingTimeInterval(-2 * hour)),
      Self.entry("c", at: Self.now.addingTimeInterval(-18 * hour)),
      Self.entry("d", at: Self.now.addingTimeInterval(-24 * 5 * hour)),
      Self.entry("e", at: Self.now.addingTimeInterval(-24 * 400 * hour)),
    ]

    let days = CallInfoLog.days(
      entries, now: Self.now, locale: Locale(identifier: "en_US"), timeZone: Self.utc)

    #expect(
      days.map(\.label) == [
        FloatingDate.today.label, FloatingDate.yesterday.label, "Sunday", "Oct 31, 2024",
      ])
    #expect(days.map { $0.entries.map(\.callID) } == [["a", "b"], ["c"], ["d"], ["e"]])
  }

  private static let durations: [(Int64?, Int64?, String?)] = [
    (0, 0, "0:00"), (0, 59_999, "0:59"), (1_000, 66_000, "1:05"), (0, 3_600_000, "1:00:00"),
    (0, 3_725_000, "1:02:05"), (nil, 9_000, nil), (0, nil, nil),
  ]

  @Test("a call that connected shows how long it talked", arguments: durations)
  func duration(connected: Int64?, ended: Int64?, text: String?) {
    let entry = Self.entry("a", at: Self.now, connected: connected, ended: ended)

    #expect(CallInfoLog.duration(entry) == text)
  }

  @Test("picking rows enters selection, toggles and leaves with the last one")
  func selection() {
    let rows = ["a", "b", "c"].map {
      CallLogRow(entry: Self.entry($0, at: Self.now), displayName: $0, isCallable: true)
    }
    var selection = CallSelection()
    #expect(!selection.isSelecting)

    selection.toggle("a")
    #expect(selection.isSelecting && selection.ids == ["a"])
    selection.toggle("b")
    #expect(selection.ids == ["a", "b"])
    selection.toggle("a")
    selection.toggle("b")
    #expect(!selection.isSelecting)

    selection.toggle("a")
    selection.toggle("b")
    selection.toggle("c")
    selection.keep(in: Array(rows.dropFirst()))
    #expect(selection.ids == ["b", "c"])
    selection.exit()
    #expect(!selection.isSelecting)
  }

  @Test("confirming the delete removes exactly the picked calls and leaves selection")
  @MainActor
  func confirmDeletesThePicked() async {
    let calls = RecordingCalls()
    let viewModel = CallsViewModel(calls: calls)
    let rows = ["a", "b", "c"].map {
      CallLogRow(entry: Self.entry($0, at: Self.now), displayName: $0, isCallable: true)
    }

    viewModel.toggle(rows[0])
    viewModel.toggle(rows[2])
    viewModel.askDeleteSelected()
    viewModel.confirm()
    while viewModel.runningJobCount > 0 { await Task.yield() }

    #expect(await calls.deleted == ["a", "c"])
    #expect(!viewModel.selection.isSelecting)
    #expect(viewModel.confirmation == nil)
  }
}

@MainActor
struct CallsTabHeaderTests {
  @Test("the Calls title is large at the top and small once the log is scrolled")
  func shrinksOnScroll() async {
    let empty = TabScreenHost(CallsScreen(viewModel: CallsViewModel()))
    let large = empty.titleInkHeight
    let log = (0..<30).map { index in
      CallLogRow(
        entry: CallLogEntry(
          callID: "call-\(index)", conversationID: "c", direction: .incoming, media: [.audio],
          outcome: .answered, createdAt: 0, connectedAt: nil, endedAt: nil),
        displayName: "Ana", isCallable: true)
    }
    var calls = RecordingCalls()
    calls.log = log
    let viewModel = CallsViewModel(calls: calls)
    await viewModel.observe()
    let tab = TabScreenHost(CallsScreen(viewModel: viewModel))
    let atTop = tab.titleInkHeight
    tab.scroll(to: 300)

    #expect(atTop == large)
    #expect(tab.titleInkHeight < large - 5)
  }
}

private actor DeletedCalls {
  var ids: [String] = []
  var started: [StartedCall] = []
  func add(_ new: [String]) { ids += new }
  func add(_ call: StartedCall) { started.append(call) }
}

struct StartedCall: Equatable {
  let media: Set<CallMedia>
  let warned: Bool
}

struct RecordingCalls: CallsFacade {
  var log: [CallLogRow] = []
  /// What a call button does, for a test that places a call.
  var availability: CallAvailability?
  private let recorder = DeletedCalls()
  var deleted: [String] { get async { await recorder.ids.sorted() } }
  var started: [StartedCall] { get async { await recorder.started } }

  func deleteCalls(callIDs: [String]) async throws { await recorder.add(callIDs) }
  func deleteLog(conversationID: String) async throws {}
  func clearLog() async throws {}
  func observeState() -> AsyncStream<CallState> { AsyncStream { $0.finish() } }
  func observeCallable(conversationID: String) -> AsyncStream<CallAvailability> {
    AsyncStream {
      if let availability { $0.yield(availability) }
      $0.finish()
    }
  }
  func observeLog() -> AsyncStream<[CallLogRow]> {
    AsyncStream {
      $0.yield(log)
      $0.finish()
    }
  }
  func observeConversationLog(conversationID: String) -> AsyncStream<[CallLogEntry]> {
    AsyncStream { $0.finish() }
  }
  func start(conversationID: String, media: Set<CallMedia>, warned: Bool) async {
    await recorder.add(StartedCall(media: media, warned: warned))
  }
  func isMailboxChat(conversationID: String) async -> Bool { false }
  func confirmMailboxWarning(callID: String?) async {}
  func setMailboxChatOpen(conversationID: String, open: Bool) async {}
  func answer(media: Set<CallMedia>) async {}
  func decline() async {}
  func pinEntered() async {}
  func hangUp() async {}
  func endCall(withConversation conversationID: String) async {}
  func endAndAnswerWaiting(callID: String) async {}
  func askBeforeAnswer(callID: String?, media: Set<CallMedia>) async -> Bool { false }
  func answerPending(callID: String) async {}
  func cancelQuestion() async {}
  func declineWaiting() async {}
  func setMuted(_ muted: Bool) async {}
  func setCameraEnabled(_ enabled: Bool) async {}
  func flipCamera() async {}
  func setSpeaker(_ on: Bool) async {}
}
