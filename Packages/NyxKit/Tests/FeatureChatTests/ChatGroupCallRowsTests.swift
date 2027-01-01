import Foundation
import NyxCallProtocol
import NyxDomain
import NyxL10n
import Testing

@testable import FeatureChat

/// The rows of a group's calls in its thread: what each says, as on Android, and where it sits
/// among the messages.
struct ChatGroupCallRowsTests {
  struct Said: CustomTestStringConvertible, Sendable {
    let name: String
    var own = false
    var joinedAt: Int64?
    var endedAt: Int64?
    var isLive = false
    let outcome: CallOutcome?
    var durationMs: Int64?

    var testDescription: String { name }
  }

  private static let said: [Said] = [
    Said(
      name: "our own call, ended", own: true, joinedAt: 2_000, endedAt: 9_000, outcome: .answered,
      durationMs: 7_000),
    Said(
      name: "joined, ended", joinedAt: 4_000, endedAt: 9_000, outcome: .answered, durationMs: 5_000),
    Said(name: "joined, not ended", joinedAt: 4_000, outcome: .answered),
    Said(name: "never joined", endedAt: 9_000, outcome: .missed),
    // Started on another device of ours, which alone knows whether anyone answered
    Said(name: "ours, never joined here", own: true, endedAt: 9_000, outcome: nil),
    // Running, or ended without a word: the strip has not answered, or does not offer it
    Said(name: "never joined, not ended", outcome: nil),
    Said(
      name: "ended as long after its start as a room lives", joinedAt: 1_000,
      endedAt: 1_000 + GroupCallLimits.roomLifetimeMs, outcome: .answered,
      durationMs: GroupCallLimits.roomLifetimeMs),
    Said(
      name: "swept after its room was gone", joinedAt: 4_000,
      endedAt: 1_001 + GroupCallLimits.roomLifetimeMs, outcome: .answered),
    Said(name: "on, offered by the strip", joinedAt: 4_000, isLive: true, outcome: .inProgress),
    Said(name: "on, not joined", isLive: true, outcome: .inProgress),
    Said(
      name: "our own, older than the row's join", own: true,
      joinedAt: GroupCall.joinNotKept, endedAt: 9_000, outcome: .answered),
    Said(
      name: "a member's, older than the row's join", joinedAt: GroupCall.joinNotKept,
      endedAt: 9_000, outcome: nil),
  ]

  @Test("should say of a group call what its row holds", arguments: said)
  func rowSays(_ said: Said) throws {
    let call = call("c", at: 1_000, own: said.own, joinedAt: said.joinedAt, endedAt: said.endedAt)

    let rows = callRows(
      buildChatRows(
        messages: [], currentUserDid: nil, groupCalls: [call],
        liveCallID: said.isLive ? "c" : nil))

    let row = try #require(rows.first)
    #expect(row.outcome == said.outcome)
    #expect(row.durationMs == said.durationMs)
    #expect(row.isLive == said.isLive)
    #expect(row.direction == (said.own ? .outgoing : .incoming))
    #expect(row.media == [.audio])
    #expect(row.timestamp == 1_000)
  }

  @Test("should word the running call, an unknown one and a missed one")
  func rowText() {
    var row = ChatRow.CallRow(
      id: "c", timestamp: 0, media: [.audio], direction: .incoming, outcome: .inProgress,
      isLive: true)
    let voice = L10n.string(.callVoiceCall)

    #expect(
      CallRowView(row: row, time: "14:05").text
        == "\(voice) · \(L10n.string(.gcallRowLive)) · 14:05")

    row.isLive = false
    row.outcome = nil
    #expect(CallRowView(row: row, time: "14:05").text == "\(voice) · 14:05")

    row.outcome = .missed
    #expect(
      CallRowView(row: row, time: "14:05").text
        == "\(voice) · \(L10n.string(.callLogMissed)) · 14:05")
  }

  @Test("should put a call by its start among the messages")
  func sitsByTime() {
    let rows = buildChatRows(
      messages: [message("a", 1_000), message("b", 3_000)], currentUserDid: nil,
      groupCalls: [call("late", at: 4_000), call("between", at: 2_000)])

    // Newest first
    #expect(order(rows) == ["call_late", "b", "call_between", "a"])
  }

  @Test("should keep a call older than the oldest message for the page that holds its time")
  func waitsForItsPage() {
    let page = [message("b", 3_000), message("c", 5_000)]
    let calls = [call("older", at: 2_000), call("newer", at: 4_000)]

    let windowed = buildChatRows(
      messages: page, currentUserDid: nil, groupCalls: calls, hasOlderMessages: true)
    let whole = buildChatRows(
      messages: [message("a", 1_000)] + page, currentUserDid: nil, groupCalls: calls)

    #expect(order(windowed) == ["c", "call_newer", "b"])
    #expect(order(whole) == ["c", "call_newer", "b", "call_older", "a"])
  }

  @Test("should keep a 1:1 call older than the oldest message for its page too")
  func oneToOneCallWaitsForItsPage() {
    let calls = [entry("older", at: 2_000), entry("newer", at: 4_000)]

    let windowed = buildChatRows(
      messages: [message("b", 3_000)], currentUserDid: nil, calls: calls, hasOlderMessages: true)

    #expect(order(windowed) == ["call_newer", "b"])
  }

  private func entry(_ id: String, at createdAt: Int64) -> CallLogEntry {
    CallLogEntry(
      callID: id, conversationID: "g", direction: .incoming, media: [.audio], outcome: .missed,
      createdAt: createdAt, connectedAt: nil, endedAt: createdAt)
  }

  private func call(
    _ id: String, at startedAt: Int64, own: Bool = false, joinedAt: Int64? = nil,
    endedAt: Int64? = nil
  ) -> GroupCall {
    GroupCall(
      callId: id, groupId: "g", starterDid: "did:a", secret: nil, video: false,
      startedAt: startedAt, endedAt: endedAt, own: own, joinedAt: joinedAt)
  }

  private func message(_ id: String, _ timestamp: Int64) -> Message {
    Message(
      id: id, conversationId: "g", senderId: "did:a", content: id, timestamp: timestamp,
      status: .delivered, type: .text)
  }

  private func callRows(_ rows: [ChatRow]) -> [ChatRow.CallRow] {
    rows.compactMap { if case .call(let call) = $0 { call } else { nil } }
  }

  /// The messages and calls of `rows`, without the date separators.
  private func order(_ rows: [ChatRow]) -> [String] {
    rows.compactMap {
      switch $0 {
      case .message(let message): message.id
      case .call(let call): call.key
      default: nil
      }
    }
  }
}
