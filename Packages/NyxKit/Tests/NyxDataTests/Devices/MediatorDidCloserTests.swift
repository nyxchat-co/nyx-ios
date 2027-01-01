import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import Testing
import os

@testable import NyxData

/// `MediatorDidCloser`: the `did-close` frame and what its answer settles.
@Suite(.timeLimit(.minutes(1)))
struct MediatorDidCloserTests {
  private struct Sent: Equatable {
    var mailbox: String?
    var type: String
    var requires: Set<MediatorFeature>
    var members: String?
    var timeout: Duration
  }

  @Test("a frame goes on the link asked for, only where close/1 is served, and is given 25 s")
  func frame() async throws {
    let sent = OSAllocatedUnfairLock(initialState: [Sent]())
    let request: @Sendable (String?) -> MediatorDidCloser.Request = { mailbox in
      { type, requires, members, timeout in
        sent.withLock {
          $0.append(
            Sent(
              mailbox: mailbox, type: type, requires: requires, members: members.serialized(),
              timeout: timeout))
        }
        return .acked
      }
    }
    let closer = MediatorDidCloser(main: request(nil), mailbox: { request($0) })

    #expect(try await closer.close([Data("a".utf8)], mailbox: nil) == .notTaken)
    #expect(try await closer.close([Data("a".utf8)], mailbox: "did:mailbox") == .notTaken)

    let expected = Sent(
      mailbox: nil, type: "https://didcomm.org/navia/1.0/did-close", requires: [.close],
      members: #"{"closings":["YQ"]}"#, timeout: .seconds(25))
    var onMailbox = expected
    onMailbox.mailbox = "did:mailbox"
    #expect(sent.withLock { $0 } == [expected, onMailbox])
  }

  @Test(
    "only a did-closed with one result for each closing settles any",
    arguments: [
      (
        #"{"results":["ok","invalid","later","new"]}"#,
        CloseAnswer.answered([.ok, .invalid, .later, .later], retryAfterSeconds: nil)
      ),
      (
        #"{"results":["ok","ok","ok","later"],"retry_after_s":30}"#,
        .answered([.ok, .ok, .ok, .later], retryAfterSeconds: 30)
      ),
      (#"{"results":["ok"]}"#, .notTaken), (#"{}"#, .notTaken), ("no", .notTaken),
    ])
  func replies(body: String, answer: CloseAnswer) {
    let reply = ControlResult.replied(type: "did-closed", body: body)
    #expect(MediatorDidCloser.answer(of: reply, sent: 4) == answer)
  }
}
