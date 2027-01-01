import Testing

@testable import NyxProtocol

/// The port of nyx-android's `MediatorDirectFrameTest`: the session of the connection AUTH's ACK,
/// the mediator's NACK and the `request_id` of a content reply, read from the body text the FFI
/// hands over (`docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle"). The
/// bodies are navia-server's own (`tests/control_plane.rs`).
struct MediatorDirectFrameTests {
  private static let nonce = "nxOV5L-Q5IU1RQVVwZqaVg"
  private static let authID = "0a7c9e43-6d54-4e3f-9a0e-8f6b2c1d4e5f"

  private func ackBody(_ session: String) -> String {
    #"{"ids":["\#(Self.authID)"],"session":\#(session)}"#
  }

  // MARK: - Session

  @Test("should read the nonce and features when the AUTH ACK carries the design's session")
  func readsDesignSession() {
    let session = MediatorDirectFrame.sessionOf(
      ackBody(#"{"nonce":"\#(Self.nonce)","features":["blob/1","push/1"]}"#)
    )

    #expect(session?.nonce == Self.nonce)
    #expect(session?.features == [.blob, .push])
  }

  @Test("should read every feature of the registry")
  func readsEveryFeature() {
    let session = MediatorDirectFrame.sessionOf(
      ackBody(
        #"{"nonce":"\#(Self.nonce)","features":["blob/1","call/2","ice-servers/1","gcall/1","push/1","apns/1","prekey/1","pay/1","slot/1","close/1"]}"#
      )
    )

    #expect(session?.features == Set(MediatorFeature.allCases))
  }

  @Test(
    "should read the pay member of the session",
    arguments: [
      (#","pay":{"enforce":true,"epoch":"2026-12","next_from":"2026-12-25"}"#, true, "2026-12"),
      (#","pay":{"epoch":"2027-01","next_from":"2026-12-25"}"#, false, "2027-01"),
    ])
  func readsPaySession(member: String, enforce: Bool, epoch: String) {
    let session = MediatorDirectFrame.sessionOf(
      ackBody(#"{"nonce":"\#(Self.nonce)","features":["pay/1"]\#(member)}"#))

    #expect(
      session?.pay == MediatorSession.Pay(enforce: enforce, epoch: epoch, nextFrom: "2026-12-25"))
  }

  @Test(
    "should read no pay member that is missing or incomplete",
    arguments: ["", #","pay":{"enforce":true}"#, #","pay":"yes""#])
  func readsNoPaySession(member: String) {
    let session = MediatorDirectFrame.sessionOf(
      ackBody(#"{"nonce":"\#(Self.nonce)","features":["pay/1"]\#(member)}"#))

    #expect(session?.pay == nil)
  }

  @Test("should report no session when the ACK has only ids")
  func noSessionWithOnlyIDs() {
    #expect(MediatorDirectFrame.sessionOf(#"{"ids":["\#(Self.authID)"]}"#) == nil)
  }

  @Test("should list no feature when features is empty, as navia-server 1_2_8 sends")
  func noFeatureForEmptyList() {
    let session = MediatorDirectFrame.sessionOf(
      ackBody(#"{"nonce":"\#(Self.nonce)","features":[]}"#)
    )

    #expect(session?.nonce == Self.nonce)
    #expect(session?.features == [])
  }

  @Test("should list no feature when features is absent or not an array")
  func noFeatureForAbsentOrNonArray() {
    let raws = [
      #"{"nonce":"\#(Self.nonce)"}"#,
      #"{"nonce":"\#(Self.nonce)","features":"blob/1"}"#,
      #"{"nonce":"\#(Self.nonce)","features":null}"#,
    ]
    for raw in raws {
      let session = MediatorDirectFrame.sessionOf(ackBody(raw))
      #expect(session?.nonce == Self.nonce, "\(raw)")
      #expect(session?.features == [], "\(raw)")
    }
  }

  @Test("should skip unknown feature names and entries that are not strings")
  func skipsUnknownAndNonStringFeatures() {
    let session = MediatorDirectFrame.sessionOf(
      ackBody(
        #"{"nonce":"\#(Self.nonce)","features":["teapot/1","BLOB/1",1,null,{"push/1":true},["call/2"],"call/2"]}"#
      )
    )

    #expect(session?.features == [.call])
  }

  @Test("should report no session when session is not an object")
  func noSessionForNonObject() {
    for raw in ["\"\(Self.nonce)\"", "null", "[]", "1", "true"] {
      #expect(MediatorDirectFrame.sessionOf(ackBody(raw)) == nil, "\(raw)")
    }
  }

  @Test(
    "should report no session when the nonce is missing, blank, not a string or outside 1 to 128 printable ASCII characters"
  )
  func noSessionForInvalidNonce() {
    let raws = [
      #"{"features":["blob/1"]}"#,
      #"{"nonce":"","features":["blob/1"]}"#,
      #"{"nonce":"   ","features":["blob/1"]}"#,
      #"{"nonce":12345,"features":["blob/1"]}"#,
      #"{"nonce":null,"features":["blob/1"]}"#,
      #"{"nonce":"\#(String(repeating: "a", count: 129))","features":["blob/1"]}"#,
      #"{"nonce":"tab\tinside","features":["blob/1"]}"#,
      #"{"nonce":"café","features":["blob/1"]}"#,
    ]
    for raw in raws {
      #expect(MediatorDirectFrame.sessionOf(ackBody(raw)) == nil, "\(raw)")
    }
  }

  @Test("should take a nonce of exactly 128 printable ASCII characters as it is")
  func takesNonceOf128Characters() {
    let nonce = "!" + String(repeating: "~", count: 126) + "A"

    #expect(
      MediatorDirectFrame.sessionOf(ackBody(#"{"nonce":"\#(nonce)","features":[]}"#))?.nonce
        == nonce
    )
  }

  @Test("should report no session for a body that is not a JSON object")
  func noSessionForNonObjectBody() {
    for raw in ["", "   ", "not json", "[]", "\"text\""] {
      #expect(MediatorDirectFrame.sessionOf(raw) == nil, "\(raw)")
    }
  }

  @Test("should keep the nonce out of the session's text")
  func keepsNonceOutOfText() throws {
    let session = try #require(
      MediatorDirectFrame.sessionOf(ackBody(#"{"nonce":"\#(Self.nonce)","features":["push/1"]}"#))
    )
    let connection = MediatorConnection(id: 7, session: session)

    #expect(!String(describing: session).contains(Self.nonce))
    #expect(!String(describing: connection).contains(Self.nonce))
    #expect(String(describing: session).contains("push/1"))
    // The debug texts, the mirror and a dump leave it out too
    #expect(!String(reflecting: session).contains(Self.nonce))
    #expect(!String(reflecting: connection).contains(Self.nonce))
    var dumped = ""
    dump(connection, to: &dumped)
    #expect(!dumped.contains(Self.nonce))
  }

  // MARK: - NACK

  @Test("should read the design's rate_limited NACK with its retry")
  func readsRateLimitedNack() {
    let nack = MediatorDirectFrame.nackOf(
      #"{"ids":["req-1"],"code":"rate_limited","retry_after_s":600}"#
    )

    #expect(nack.ids == ["req-1"])
    #expect(nack.code == .rateLimited)
    #expect(nack.retryAfterSeconds == 600)
  }

  @Test("should read closed beside gone only, and only when it is true")
  func closedBesideGone() {
    let table: [(String, Bool)] = [
      (#""code":"gone","closed":true"#, true), (#""code":"gone""#, false),
      (#""code":"gone","closed":false"#, false), (#""code":"gone","closed":"true""#, false),
      (#""code":"gone","closed":1"#, false), (#""code":"forbidden","closed":true"#, false),
    ]
    for (fields, closed) in table {
      let nack = MediatorDirectFrame.nackOf(#"{"ids":["req-1"],\#(fields)}"#)
      #expect(nack.closed == closed, "\(fields)")
    }
  }

  @Test("should read update_required as its own code, with no retry")
  func readsUpdateRequired() {
    let nack = MediatorDirectFrame.nackOf(
      #"{"ids":["f-1"],"code":"update_required","retry_after_s":30}"#)

    #expect(nack.code == .updateRequired)
    #expect(nack.retryAfterSeconds == nil)
  }

  @Test("should map each of the eleven codes to itself")
  func mapsEveryCode() {
    #expect(NackCode.allCases.count == 11)
    for code in NackCode.allCases {
      let nack = MediatorDirectFrame.nackOf(#"{"ids":["req-1"],"code":"\#(code.rawValue)"}"#)
      #expect(nack.code == code)
      #expect(nack.retryAfterSeconds == nil)
    }
  }

  @Test("should read an unknown, misspelt, missing or non-string code as unavailable")
  func readsUnknownCodeAsUnavailable() {
    let raws = [
      #"{"ids":["req-1"],"code":""}"#,
      #"{"ids":["req-1"],"code":"teapot"}"#,
      #"{"ids":["req-1"],"code":"RATE_LIMITED"}"#,
      #"{"ids":["req-1"],"code":"rate-limited"}"#,
      #"{"ids":["req-1"]}"#,
      #"{"ids":["req-1"],"code":7}"#,
      #"{"ids":["req-1"],"code":null}"#,
    ]
    for raw in raws {
      #expect(MediatorDirectFrame.nackOf(raw).code == .unavailable, "\(raw)")
    }
  }

  @Test(
    "should keep retry_after_s for unavailable, an unknown code read as unavailable included"
  )
  func keepsRetryForUnavailable() {
    #expect(
      MediatorDirectFrame.nackOf(#"{"ids":["req-1"],"code":"unavailable","retry_after_s":30}"#)
        .retryAfterSeconds == 30
    )
    #expect(
      MediatorDirectFrame.nackOf(#"{"ids":["req-1"],"code":"teapot","retry_after_s":30}"#)
        .retryAfterSeconds == 30
    )
  }

  @Test("should drop retry_after_s on every code other than rate_limited and unavailable")
  func dropsRetryOnOtherCodes() {
    for code in NackCode.allCases where !code.mayCarryRetryAfter {
      let nack = MediatorDirectFrame.nackOf(
        #"{"ids":["req-1"],"code":"\#(code.rawValue)","retry_after_s":30}"#
      )
      #expect(nack.code == code)
      #expect(nack.retryAfterSeconds == nil, "\(code.rawValue)")
    }
  }

  @Test("should drop a retry_after_s that is not a positive whole number")
  func dropsNonPositiveOrFractionalRetry() {
    // org.json reads 1.5, 600.0, 1e3 and a whole number past the Long range as a double, and
    // optLong would coerce those and the numeric string to a Long
    let raws = [
      "0", "-5", "1.5", "600.0", "1e3", "\"600\"", "null", "true", "99999999999999999999",
    ]
    for raw in raws {
      let nack = MediatorDirectFrame.nackOf(
        #"{"ids":["req-1"],"code":"rate_limited","retry_after_s":\#(raw)}"#
      )
      #expect(nack.retryAfterSeconds == nil, "\(raw)")
      #expect(nack.code == .rateLimited, "\(raw)")
    }
  }

  @Test("should keep a retry_after_s beyond the Int range")
  func keepsRetryBeyondIntRange() {
    let nack = MediatorDirectFrame.nackOf(
      #"{"ids":["req-1"],"code":"unavailable","retry_after_s":4294967296}"#
    )

    #expect(nack.retryAfterSeconds == 4_294_967_296)
  }

  @Test("should read NACK ids by the rule of an ACK's ids")
  func readsNackIDsAsAckIDs() {
    #expect(
      MediatorDirectFrame.nackOf(#"{"ids":["a","","b"],"code":"invalid"}"#).ids == ["a", "b"])
    #expect(MediatorDirectFrame.nackOf(#"{"ids":"a","code":"invalid"}"#).ids == [])
    #expect(MediatorDirectFrame.nackOf(#"{"code":"invalid"}"#).ids == [])
  }

  @Test("should read a body that is not a JSON object as a NACK naming nothing, unavailable")
  func readsNonObjectAsEmptyNack() {
    for raw in ["", "not json", "[]"] {
      let nack = MediatorDirectFrame.nackOf(raw)
      #expect(nack.ids == [], "\(raw)")
      #expect(nack.code == .unavailable, "\(raw)")
      #expect(nack.retryAfterSeconds == nil, "\(raw)")
    }
  }

  // MARK: - Content reply

  @Test("should read request_id when it is a non-blank string")
  func readsRequestID() {
    #expect(
      MediatorDirectFrame.requestIDOf(#"{"request_id":"req-1","url":"https://example.org/blob"}"#)
        == "req-1"
    )
  }

  @Test("should report no request_id when it is missing, blank or not a string")
  func noRequestIDWhenMissingBlankOrNonString() {
    let raws = [
      #"{"url":"x"}"#,
      #"{"request_id":""}"#,
      #"{"request_id":"  "}"#,
      #"{"request_id":7}"#,
      #"{"request_id":null}"#,
      #"{"request_id":["req-1"]}"#,
      "not json",
      "",
    ]
    for raw in raws {
      #expect(MediatorDirectFrame.requestIDOf(raw) == nil, "\(raw)")
    }
  }

  @Test("should keep a reply's body out of the result's text")
  func keepsReplyBodyOutOfText() {
    let body = #"{"request_id":"req-1","token":"secret-grant-token"}"#
    let result = ControlResult.replied(
      type: "https://didcomm.org/navia/1.0/blob-upload-grant",
      body: body
    )

    let text = String(describing: result)

    #expect(!text.contains("secret-grant-token"))
    #expect(!text.contains("req-1"))
    // The debug text and a dump leave it out too
    #expect(!String(reflecting: result).contains("secret-grant-token"))
    var dumped = ""
    dump(result, to: &dumped)
    #expect(!dumped.contains("secret-grant-token"))
  }

  // MARK: - The hello and min_client

  @Test("should read the challenge of the mediator's hello")
  func readsHelloChallenge() {
    let frame =
      #"{"type":"\#(MediatorDirectFrame.typeHello)","challenge":"yB3_hQ0xk-2pLm9Wq7TzAg"}"#

    #expect(MediatorDirectFrame.helloChallengeOf(frame) == "yB3_hQ0xk-2pLm9Wq7TzAg")
  }

  @Test("should read no challenge from a frame that is not a well-formed hello")
  func readsNoChallengeFromOtherFrames() {
    let hello = MediatorDirectFrame.typeHello
    let frames = [
      #"{"type":"\#(hello)"}"#,
      #"{"type":"\#(hello)","challenge":""}"#,
      #"{"type":"\#(hello)","challenge":"has space"}"#,
      #"{"type":"\#(hello)","challenge":"a+b/c"}"#,
      #"{"type":"\#(hello)","challenge":7}"#,
      #"{"type":"https://didcomm.org/navia/1.0/ack","challenge":"abc"}"#,
      #"{"challenge":"abc"}"#,
      "AUTH_FAILED: nope",
      "",
      #"{"type":"\#(hello)","challenge":"\#(String(repeating: "A", count: 129))"}"#,
    ]
    for frame in frames {
      #expect(MediatorDirectFrame.helloChallengeOf(frame) == nil, "\(frame.prefix(60))")
    }
  }

  @Test("should read min_client from the session, and 0 when it is missing or out of range")
  func readsMinClient() {
    func minClient(_ value: String) -> Int64? {
      MediatorDirectFrame.sessionOf(
        #"{"ids":["a"],"session":{"nonce":"n","features":[]\#(value)}}"#)?.minClient
    }

    #expect(minClient(#","min_client":7"#) == 7)
    #expect(minClient(#","min_client":4294967295"#) == 4_294_967_295)
    #expect(minClient("") == 0)
    #expect(minClient(#","min_client":4294967296"#) == 0)
    #expect(minClient(#","min_client":-1"#) == 0)
    #expect(minClient(#","min_client":"7""#) == 0)
    #expect(minClient(#","min_client":1.5"#) == 0)
  }
}

/// The proof-of-work offer of the hello of the mediator's onion listener
/// (`docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle").
struct MediatorHelloPowTests {
  private func hello(pow: String) -> String {
    #"{"type":"\#(MediatorDirectFrame.typeHello)","challenge":"AAAAAAAAAAAAAAAAAAAAAA","pow":\#(pow)}"#
  }

  @Test("the offer of a hello is read as written, the algorithm included")
  func readsTheOffer() {
    let offer = MediatorDirectFrame.helloPowOf(
      hello(pow: #"{"alg":"sha256","bits_known":12,"bits_new":20}"#))

    #expect(offer == PowOffer(alg: "sha256", bitsKnown: 12, bitsNew: 20))
  }

  @Test("an unknown algorithm is returned for the caller to refuse")
  func keepsTheAlgorithm() {
    let offer = MediatorDirectFrame.helloPowOf(
      hello(pow: #"{"alg":"blake3","bits_known":1,"bits_new":2}"#))

    #expect(offer?.alg == "blake3")
  }

  @Test("a hello with no offer, or an offer with a bad number, is no offer")
  func badOffers() {
    let plain =
      #"{"type":"\#(MediatorDirectFrame.typeHello)","challenge":"AAAAAAAAAAAAAAAAAAAAAA"}"#
    #expect(MediatorDirectFrame.helloPowOf(plain) == nil)
    for pow in [
      #"{"alg":"sha256","bits_known":-1,"bits_new":20}"#,
      #"{"alg":"sha256","bits_known":12,"bits_new":65}"#,
      #"{"alg":"sha256","bits_known":"12","bits_new":20}"#,
      #"{"alg":"sha256","bits_known":12.5,"bits_new":20}"#,
      #"{"alg":5,"bits_known":12,"bits_new":20}"#,
      #"{"bits_known":12,"bits_new":20}"#,
    ] {
      #expect(MediatorDirectFrame.helloPowOf(hello(pow: pow)) == nil, "\(pow)")
    }
  }

  @Test("a frame that is not a hello carries no offer")
  func notAHello() {
    let frame =
      #"{"type":"other","challenge":"AAAAAAAAAAAAAAAAAAAAAA","pow":{"alg":"sha256","bits_known":1,"bits_new":2}}"#
    #expect(MediatorDirectFrame.helloPowOf(frame) == nil)
  }
}
