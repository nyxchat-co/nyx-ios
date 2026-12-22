import Foundation
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxWhistle

/// The control plane on a whistle account's own link: a frame goes from the whistle DID on the
/// account's socket, the answer is read off the same socket, and nothing is written when the link
/// is not up or its session lacks the feature. Mirrors nyx-android's `WhistleControl` tests of
/// `WhistleLinksTest`.
@Suite(.timeLimit(.minutes(1)))
struct WhistleControlTests {
  static let did = WhistleLinksTests.did
  static let type = "https://didcomm.org/navia/1.0/blob-upload"
  static let replyType = "https://didcomm.org/navia/1.0/blob-upload-grant"

  let rig = WhistleLinksTests()

  /// The request, started on a task, and the frame it wrote on `socket`.
  private func send(
    _ socket: ScriptedSocket, requires: Set<MediatorFeature> = [.blob],
    timeout: Duration = .seconds(30)
  ) async throws -> (reply: Task<ControlReply, any Error>, frame: JSONObject) {
    let links = rig.links
    let reply = Task {
      try await links.request(
        whistleDid: Self.did, type: Self.type, requires: requires,
        members: JSONObject(["ct_size": .integer(1_000)]), timeout: timeout)
    }
    #expect(await waitUntil { socket.sent.count == 2 })
    return (reply, try JSONObject(parsing: socket.sent[1]))
  }

  private func answer(_ socket: ScriptedSocket, to frame: JSONObject, type: String, body: String) {
    socket.push(
      #"{"id":"r-1","type":"\#(type)","from":"\#(WhistleLinksTests.mediator)","to":["\#(Self.did)"],"body":\#(body)}"#
    )
  }

  @Test("a request is written from the whistle DID to the mediator with the session's nonce")
  func frameShape() async throws {
    let socket = try await rig.bringUp(Self.did, features: ["blob/1"])

    let (reply, frame) = try await send(socket)

    #expect(frame.optString("type") == Self.type)
    #expect(frame.optString("from") == Self.did)
    #expect(frame.optJSONArray("to")?.optString(0) == WhistleLinksTests.mediator)
    let body = try #require(frame.optJSONObject("body"))
    #expect(body.optString("session") == WhistleLinksTests.nonce)
    #expect(body.optLong("ct_size") == 1_000)
    #expect(!frame.optString("id").isEmpty)
    reply.cancel()
  }

  @Test("a content reply that names the request is its answer, tagged with the socket")
  func contentReply() async throws {
    let socket = try await rig.bringUp(Self.did, features: ["blob/1"])
    let (reply, frame) = try await send(socket)

    answer(
      socket, to: frame, type: Self.replyType,
      body: #"{"request_id":"\#(frame.optString("id"))","blob":"b"}"#)

    let answered = try await reply.value
    guard case .replied(let type, let body) = answered.result else {
      Issue.record("expected a reply, got \(answered.result)")
      return
    }
    #expect(type == Self.replyType)
    #expect(body.contains("\"blob\""))
    #expect(answered.connectionId > 0)
  }

  @Test("a NACK and a plain ACK that name the request are its answer")
  func nackAndAck() async throws {
    for (frameType, expected) in [
      (MediatorPlaintext.typeNack, ControlResult.nacked(code: .forbidden, retryAfterSeconds: nil)),
      (MediatorPlaintext.typeAck, ControlResult.acked),
    ] {
      let rig = WhistleLinksTests()
      let socket = try await rig.bringUp(Self.did, features: ["blob/1"])
      let links = rig.links
      let reply = Task {
        try await links.request(
          whistleDid: Self.did, type: Self.type, requires: [.blob], members: JSONObject(),
          timeout: .seconds(30))
      }
      #expect(await waitUntil { socket.sent.count == 2 })
      let id = try JSONObject(parsing: socket.sent[1]).optString("id")
      let code = frameType == MediatorPlaintext.typeNack ? #","code":"forbidden""# : ""
      socket.push(
        #"{"id":"x","type":"\#(frameType)","from":"\#(WhistleLinksTests.mediator)","to":["\#(Self.did)"],"body":{"ids":["\#(id)"]\#(code)}}"#
      )

      #expect(try await reply.value.result == expected)
    }
  }

  @Test("a request the mediator does not answer in time ends as timed out")
  func timesOut() async throws {
    let socket = try await rig.bringUp(Self.did, features: ["blob/1"])
    let finished = Recorded<ControlResult>()
    let links = rig.links
    let request = Task {
      let reply = try await links.request(
        whistleDid: Self.did, type: Self.type, requires: [.blob], members: JSONObject(),
        timeout: .seconds(10))
      finished.append(reply.result)
    }
    #expect(await waitUntil { socket.sent.count == 2 })

    #expect(
      await waitUntil {
        rig.clock.advance(by: .seconds(11))
        return !finished.values.isEmpty
      })

    #expect(finished.values == [.timedOut])
    request.cancel()
  }

  @Test("a socket that ends under a request answers it as lost and the link is dialled again")
  func connectionLost() async throws {
    let socket = try await rig.bringUp(Self.did, features: ["blob/1"])
    let (reply, _) = try await send(socket)

    socket.drop()

    #expect(try await reply.value.result == .connectionLost)
    #expect(
      await waitUntil {
        rig.clock.advance(by: .seconds(1))
        return rig.sockets.opened.count >= 2
      })
  }

  @Test("a request with no authenticated link writes nothing and wakes the link")
  func notConnected() async throws {
    rig.links.onSessionOpen()

    let reply = try await rig.links.request(
      whistleDid: Self.did, type: Self.type, requires: [.blob], members: JSONObject(),
      timeout: .seconds(30))

    #expect(reply == ControlReply(result: .notSent(.notConnected), connectionId: 0))
    #expect(await waitUntil { rig.sockets.opened.count == 1 })
  }

  @Test(
    "a session without the feature, or none at all, is sent nothing",
    arguments: [
      (nil as [String]?, ControlResult.Reason.noSession),
      ([] as [String]?, ControlResult.Reason.featureNotListed),
    ])
  func sessionDoesNotList(features: [String]?, reason: ControlResult.Reason) async throws {
    let rig = WhistleLinksTests()
    let socket = try await rig.bringUp(Self.did, features: features)

    let reply = try await rig.links.request(
      whistleDid: Self.did, type: Self.type, requires: [.blob], members: JSONObject(),
      timeout: .seconds(30))

    #expect(reply.result == .notSent(reason))
    #expect(reply.connectionId > 0)
    #expect(socket.sent.count == 1)
  }

  @Test("each socket of a link has its own connection id")
  func connectionIdsDiffer() async throws {
    let first = try await rig.bringUp(Self.did, features: ["blob/1"])
    let (lost, _) = try await send(first)
    first.drop()
    let before = try await lost.value.connectionId

    #expect(
      await waitUntil {
        rig.clock.advance(by: .seconds(1))
        return rig.sockets.sockets.count == 2
      })
    let second = rig.sockets.sockets[1]
    try await rig.acknowledgeAuth(second, features: ["blob/1"])
    #expect(await waitUntil { rig.links.isUp(Self.did) })
    let (next, frame) = try await send(second)
    second.push(rig.mediatorAck(for: frame.optString("id"), to: Self.did))

    #expect(try await next.value.connectionId > before)
  }

  @Test("each link that authenticates is announced, by its whistle DID")
  func authentications() async throws {
    let announced = Recorded<String>()
    let stream = rig.links.authentications()
    let listening = Task { for await did in stream { announced.append(did) } }
    defer { listening.cancel() }

    _ = try await rig.bringUp(Self.did)

    #expect(await waitUntil { announced.values == [Self.did] })
  }
}
