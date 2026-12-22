import Foundation
import NyxFixtures
import NyxFoundation
import Testing
import os

@testable import NyxProtocol

/// The invite-key directory against the frames of navia-server's `tests/fixtures/prekey/`, read and
/// written as the mediator defines them, and the results of a request as nyx-android's
/// `MediatorInviteKeysTest` tells them apart.
struct PrekeyExchangeTests {
  private func fixture(_ name: String) throws -> JSONObject {
    try JSONObject(parsing: String(decoding: Fixtures.data("prekey/\(name)"), as: UTF8.self))
  }

  private func body(_ name: String) throws -> JSONObject {
    try #require(try fixture(name).optJSONObject("body"))
  }

  private let did = "did:peer:2.Ez6LSinvite-code-did"
  private let kem = Data((0..<1184).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) })

  /// A sender that answers each call with the next of `answers` and counts the calls.
  private final class Script: Sendable {
    private let answers: OSAllocatedUnfairLock<[ControlResult]>
    let calls = OSAllocatedUnfairLock(initialState: 0)

    init(_ answers: [ControlResult]) { self.answers = OSAllocatedUnfairLock(initialState: answers) }

    var send: PrekeyExchange.Send {
      { [self] _, _ in
        calls.withLock { $0 += 1 }
        return answers.withLock { $0.count > 1 ? $0.removeFirst() : $0[0] }
      }
    }
  }

  private func reply(_ members: [String: JSONValue]) -> ControlResult {
    var object = JSONObject(["request_id": .string("r")])
    for (name, value) in members { object[name] = value }
    return .replied(type: PrekeyExchange.typePrekey, body: object.compactText)
  }

  private var stored: ControlResult { reply(["did": .string(did)]) }

  private func withKem(_ text: String, did: String? = nil) -> ControlResult {
    reply(["did": .string(did ?? self.did), "kem": .string(text)])
  }

  // MARK: - The server's frames

  @Test("a put is written with the members the server reads")
  func putMembers() throws {
    let put = try body("prekey-put.json")
    let kem = try #require(Base64Url.decode(put.optString("kem"), length: 1184))

    let members = try #require(PrekeyExchange.putMembers(did: put.optString("did"), kem: kem))

    #expect(members.optString("did") == put.optString("did"))
    #expect(members.optString("kem") == put.optString("kem"))
    #expect(Set(members.keys) == ["did", "kem"])
    #expect(try fixture("prekey-put.json").optString("type") == PrekeyExchange.typePut)
    #expect(try fixture("prekey-get.json").optString("type") == PrekeyExchange.typeGet)
    #expect(
      Set(try #require(PrekeyExchange.getMembers(did: put.optString("did"))).keys) == ["did"])
  }

  @Test("the reply of a stored put and the reply of a get are read")
  func replies() throws {
    let put = try body("prekey-put.json")
    let storedText = try body("prekey-put-reply.json").compactText
    let got = try body("prekey-reply.json")
    let did = put.optString("did")

    #expect(try fixture("prekey-reply.json").optString("type") == PrekeyExchange.typePrekey)
    #expect(PrekeyExchange.isStoredReply(storedText, did: did))
    #expect(!PrekeyExchange.isStoredReply(storedText, did: "did:peer:2.EzOther"))
    #expect(PrekeyExchange.kem(of: storedText, did: did) == nil)
    #expect(
      PrekeyExchange.kem(of: got.compactText, did: did) == Base64Url.decode(got.optString("kem")))
    #expect(PrekeyExchange.kem(of: got.compactText, did: "did:peer:2.EzOther") == nil)
  }

  @Test("a key that is not 1184 canonical bytes is not read")
  func badKeys() throws {
    let got = try body("prekey-reply.json")
    let did = got.optString("did")
    let key = try #require(Base64Url.decode(got.optString("kem")))

    #expect(PrekeyExchange.kem(of: got.compactText, did: did) != nil)
    for bad in [
      Base64Url.encode(key.prefix(1183)), Base64Url.encode(key + [0]), key.base64EncodedString(),
    ] {
      var changed = got
      changed["kem"] = .string(bad)
      #expect(PrekeyExchange.kem(of: changed.compactText, did: did) == nil)
    }
    #expect(PrekeyExchange.putMembers(did: did, kem: key.prefix(1183)) == nil)
    #expect(PrekeyExchange.putMembers(did: "", kem: key) == nil)
    #expect(PrekeyExchange.kem(of: "not json", did: did) == nil)
  }

  @Test("each NACK of the fixtures is read with the code the server writes")
  func nackFixtures() throws {
    for (name, code): (String, NackCode) in [
      ("nack-forbidden.json", .forbidden), ("nack-gone.json", .gone),
      ("nack-invalid.json", .invalid), ("nack-rate-limited.json", .rateLimited),
    ] {
      #expect(try body(name).optString("code") == code.rawValue, "\(name)")
    }
    #expect(try body("nack-rate-limited.json").optLong("retry_after_s") == 42)
  }

  // MARK: - Results

  @Test("a put is stored only on the prekey reply for its did")
  func putIsStored() async throws {
    let result = try await PrekeyExchange.publish(did: did, kem: kem, send: Script([stored]).send)
    #expect(result.map { _ in "stored" } == .ok("stored"))
  }

  @Test("a put that is not stored fails for good unless the cause may pass")
  func putFailures() async throws {
    let permanent: [ControlResult] = [
      .acked, .notSent(.featureNotListed), .notSent(.noSession),
      .nacked(code: .forbidden, retryAfterSeconds: nil),
      .nacked(code: .invalid, retryAfterSeconds: nil),
      reply(["did": .string("did:peer:2.EzOther")]),
      .replied(type: "https://didcomm.org/navia/1.0/ack", body: "{}"),
    ]
    let transient: [ControlResult] = [
      .nacked(code: .rateLimited, retryAfterSeconds: 42),
      .nacked(code: .unavailable, retryAfterSeconds: nil),
      .nacked(code: .staleSession, retryAfterSeconds: nil), .notSent(.notConnected),
      .notSent(.sessionClosing), .connectionLost,
    ]
    for answer in permanent {
      let result = try await PrekeyExchange.publish(did: did, kem: kem, send: Script([answer]).send)
      #expect(result.map { _ in 0 } == .failed(permanent: true), "\(answer)")
    }
    for answer in transient {
      let result = try await PrekeyExchange.publish(did: did, kem: kem, send: Script([answer]).send)
      #expect(result.map { _ in 0 } == .failed(permanent: false), "\(answer)")
    }
  }

  @Test("a fetch hands over the stored key")
  func fetchOk() async throws {
    let result = try await PrekeyExchange.fetch(
      did: did, send: Script([withKem(Base64Url.encode(kem))]).send)
    #expect(result == .ok(kem))
  }

  @Test("a fetch fails for good on gone, a bare ACK, another did and a key that is not canonical")
  func fetchFailures() async throws {
    let answers: [ControlResult] = [
      .nacked(code: .gone, retryAfterSeconds: nil), .acked,
      withKem(Base64Url.encode(kem), did: "did:peer:2.EzOther"),
      withKem(Base64Url.encode(kem.prefix(1183))), withKem(kem.base64EncodedString()),
      reply(["did": .string(did)]),
    ]
    for answer in answers {
      let result = try await PrekeyExchange.fetch(did: did, send: Script([answer]).send)
      #expect(result == .failed(permanent: true), "\(answer)")
    }
  }

  @Test("a request is asked again once after a timeout, and not after a lost connection")
  func retry() async throws {
    let timedOutThenKey = Script([.timedOut, withKem(Base64Url.encode(kem))])
    #expect(try await PrekeyExchange.fetch(did: did, send: timedOutThenKey.send) == .ok(kem))
    #expect(timedOutThenKey.calls.withLock { $0 } == 2)

    let alwaysTimedOut = Script([.timedOut])
    #expect(
      try await PrekeyExchange.fetch(did: did, send: alwaysTimedOut.send)
        == .failed(permanent: false))
    #expect(alwaysTimedOut.calls.withLock { $0 } == 2)

    let lost = Script([.connectionLost])
    #expect(try await PrekeyExchange.fetch(did: did, send: lost.send) == .failed(permanent: false))
    #expect(lost.calls.withLock { $0 } == 1)

    let refused = Script([.nacked(code: .rateLimited, retryAfterSeconds: 5)])
    #expect(
      try await PrekeyExchange.fetch(did: did, send: refused.send) == .failed(permanent: false))
    #expect(refused.calls.withLock { $0 } == 1)
  }

  @Test("a request that cannot be written is not sent")
  func notWritten() async throws {
    let script = Script([stored])
    let noDid = try await PrekeyExchange.publish(did: "", kem: kem, send: script.send)
    let shortKem = try await PrekeyExchange.publish(
      did: did, kem: kem.prefix(10), send: script.send)
    #expect(noDid.map { _ in 0 } == .failed(permanent: true))
    #expect(shortKem.map { _ in 0 } == .failed(permanent: true))
    #expect(try await PrekeyExchange.fetch(did: "", send: script.send) == .failed(permanent: true))
    #expect(script.calls.withLock { $0 } == 0)
  }
}
