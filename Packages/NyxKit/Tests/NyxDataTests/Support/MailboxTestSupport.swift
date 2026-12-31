import Foundation
import NyxDomain
import NyxProtocol
import os

/// A `MailboxChannel` that records what it is asked to send and answers every send with an ACK.
final class RecordingMailboxChannel: MailboxChannel {
  struct Rotation: Equatable {
    let mailboxDid: String
    let oldDid: String
    let to: String
  }

  private let sent = OSAllocatedUnfairLock(initialState: [Rotation]())
  var rotations: [Rotation] { sent.withLock { $0 } }
  private let frames = OSAllocatedUnfairLock(initialState: [String: [String]]())
  /// The envelopes of the rotations sent to `did`, in order.
  func envelopes(to did: String) -> [String] { frames.withLock { $0[did] ?? [] } }

  /// What `bringUp` answers.
  let linkComes = OSAllocatedUnfairLock(initialState: true)
  /// What `request` answers.
  let reply = OSAllocatedUnfairLock(initialState: ControlResult.acked)
  private let ended = OSAllocatedUnfairLock(
    initialState: (closed: [String](), abandoned: [String]()))
  var closed: [String] { ended.withLock { $0.closed } }
  var abandoned: [String] { ended.withLock { $0.abandoned } }

  func bringUp(_ mailboxDid: String, timeout: Duration) async -> Bool { linkComes.withLock { $0 } }
  func pin(_ mailboxDid: String) {}
  func unpin(_ mailboxDid: String) {}

  func sendRotation(mailboxDid: String, from oldDid: String, to: String, envelope: String)
    async throws -> AckResult
  {
    sent.withLock { $0.append(Rotation(mailboxDid: mailboxDid, oldDid: oldDid, to: to)) }
    frames.withLock { $0[to, default: []].append(envelope) }
    if refused.withLock({ $0.contains(to) }) { return .notConnected }
    return rotationAnswer.withLock { $0 }
  }

  /// What `sendRotation` answers for a peer that is not in `refused`.
  let rotationAnswer = OSAllocatedUnfairLock(initialState: AckResult.acked)
  /// The peers whose rotation the mediator does not take.
  let refused = OSAllocatedUnfairLock(initialState: Set<String>())

  func close(_ mailboxDid: String) async -> Bool {
    ended.withLock { $0.closed.append(mailboxDid) }
    return closeAnswers.withLock { $0.isEmpty ? true : $0.removeFirst() }
  }

  /// What each `close` answers, in order; true once they run out.
  func scriptClose(_ answers: Bool...) { closeAnswers.withLock { $0 = answers } }
  private let closeAnswers = OSAllocatedUnfairLock(initialState: [Bool]())
  func abandon(_ mailboxDid: String) async { ended.withLock { $0.abandoned.append(mailboxDid) } }

  struct Request: Equatable {
    let whistleDid: String
    let type: String
  }

  private let asked = OSAllocatedUnfairLock(initialState: [Request]())
  var requests: [Request] { asked.withLock { $0 } }

  func request(
    whistleDid: String, type: String, requires: Set<MediatorFeature>, members: JSONObject,
    id: String?, timeout: Duration
  ) async throws -> ControlReply {
    asked.withLock { $0.append(Request(whistleDid: whistleDid, type: type)) }
    return ControlReply(result: reply.withLock { $0 }, connectionId: 1)
  }

  func authentications() -> AsyncStream<String> { AsyncStream { $0.finish() } }
}
