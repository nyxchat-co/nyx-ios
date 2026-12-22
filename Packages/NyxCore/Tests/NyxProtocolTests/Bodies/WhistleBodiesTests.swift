import Foundation
import NyxFoundation
import Testing

@testable import NyxProtocol

/// The whistle bodies: the body-level cases of nyx-android's `WhistleRepositoryImplTest`, under its
/// test names and with its JSON (`acceptJson`, `closeJson`), which the `body_whistle_*` fixtures
/// hold.
struct WhistleBodiesTests {
  static let orgId = "org_demo_news"
  static let nonce = String(repeating: "A", count: 43)
  static let firstMessage = "There is something you should know."
  static let autoReply = "Thanks - a journalist will read this within 2 working days."
  static let closeNote = "Thank you. We have what we need."
  static let threadDid = "did:peer:2.Ez6LSthread"

  // MARK: - open

  @Test("should build the open envelope exactly as the protocol defines it")
  func encodesTheOpen() throws {
    let body = WhistleOpenBody(orgId: Self.orgId, nonce: Self.nonce).encoded()

    #expect(body["org_id"] == .string(Self.orgId))
    #expect(body["protocol"] == "2.0")
    // No text: the first message is queued and goes to the thread DID after the accept
    #expect(body["text"] == nil)
    // With the test's nonce in place of a random one
    #expect(
      body.compactText
        == #"{"org_id":"org_demo_news","nonce":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA","protocol":"2.0"}"#
    )
  }

  @Test("should put nothing identifying in the open body")
  func putsThreeMembersInTheOpen() {
    let body = WhistleOpenBody(orgId: Self.orgId, nonce: Self.nonce).encoded()

    #expect(body.keys == ["org_id", "nonce", "protocol"])
  }

  @Test("should send the first message without U+0000 and store it the same way")
  func stripsNulBeforeTheStore() {
    // The caller strips it, and stores the text the organisation later receives
    #expect(
      AndroidText.withoutNul("There is\u{0} something\u{0} you should know.") == Self.firstMessage)
  }

  // MARK: - accept

  @Test("should rebind the organisation to its thread DID and activate the conversation")
  func readsTheAccept() {
    let accept = WhistleAcceptBody.decode(acceptBody())

    #expect(
      accept
        == WhistleAcceptBody(
          nonce: Self.nonce, orgId: Self.orgId, threadDid: Self.threadDid, autoReply: nil,
          features: PeerFeatures(features: [])
        )
    )
  }

  @Test("should name the thread DID the organisation participant is rebound to")
  func readsTheThreadDid() throws {
    #expect(try #require(WhistleAcceptBody.decode(acceptBody())).threadDid == Self.threadDid)
  }

  @Test("should read no thread DID from an accept that has none, or an empty or non-text one")
  func readsNoThreadDid() throws {
    for value: JSONValue? in [nil, "", .null, 7, ["did:peer:2.Ez6LSthread"]] {
      var body = try #require(acceptBody().objectValue)
      body["thread_did"] = value
      // The accept itself still reads: the repository drops it, with its own reason
      #expect(
        try #require(WhistleAcceptBody.decode(.object(body))).threadDid == nil,
        "\(String(describing: value))")
    }
  }

  @Test("should hand over the thread DID as written, for the repository to validate")
  func keepsTheThreadDidRaw() throws {
    var body = try #require(acceptBody().objectValue)
    body["thread_did"] = "not a did"
    #expect(try #require(WhistleAcceptBody.decode(.object(body))).threadDid == "not a did")
  }

  @Test(
    "should keep what the accept says the organisation takes as the thread's record, before the rebind"
  )
  func readsTheAcceptsFeatures() throws {
    let accept = try #require(WhistleAcceptBody.decode(acceptBody(attachments: true)))

    #expect(
      accept.features
        == PeerFeatures(
          features: [PeerFeatures.attachments1],
          attachments: AttachmentCapabilities(
            send: [.image], receive: [.image, .voice, .file], maxBytes: 104_857_600)
        )
    )
  }

  @Test(
    "should keep a record for an accept that says nothing of attachments, and none for an accept it drops or ignores"
  )
  func readsAnAcceptWithoutAttachmentsAsTakingNothing() throws {
    let plain = try #require(WhistleAcceptBody.decode(acceptBody()))
    let withAttachments = try #require(acceptBody(attachments: true).objectValue)
    let broken = try #require(
      WhistleAcceptBody.decode(.object(withAttachments.with("attachments", "x")))
    )

    #expect(plain.features == PeerFeatures(features: []))
    #expect(broken.features == PeerFeatures(features: []))
  }

  @Test("should store a non-empty auto reply under the accept message id")
  func readsTheAutoReply() throws {
    #expect(
      try #require(WhistleAcceptBody.decode(acceptBody(autoReply: Self.autoReply))).autoReply
        == Self.autoReply)
  }

  @Test("should store no message when the accept carries no auto reply")
  func readsNoAutoReply() throws {
    for autoReply: JSONValue? in [nil, "", " \n", .null, 5] {
      var body = try #require(acceptBody().objectValue)
      body["auto_reply"] = autoReply
      #expect(
        try #require(WhistleAcceptBody.decode(.object(body))).autoReply == nil,
        "\(String(describing: autoReply))")
    }
  }

  @Test("drops an accept without a nonce or an organisation, as handleWhistleAccept does")
  func refusesAnAcceptWithoutRequiredFields() throws {
    let body = try #require(acceptBody().objectValue)
    for member in ["nonce", "org_id"] {
      for value: JSONValue? in [nil, "", .null, 7] {
        var broken = body
        broken[member] = value
        #expect(
          WhistleAcceptBody.decode(.object(broken)) == nil, "\(member) \(String(describing: value))"
        )
      }
    }
    #expect(WhistleAcceptBody.decode(nil) == nil)
  }

  @Test("reads the accept fixture")
  func readsTheAcceptFixture() throws {
    let accept = WhistleAcceptBody.decode(.object(try fixtureObject("body_whistle_accept.json")))

    #expect(
      accept
        == WhistleAcceptBody.decode(acceptBody(autoReply: Self.autoReply, attachments: true)))
    #expect(accept?.threadDid == Self.threadDid)
    #expect(accept?.autoReply == Self.autoReply)
    #expect(accept?.features.supportsAttachments == true)
  }

  // MARK: - close

  @Test("should close the conversation when the organisation closes the thread")
  func readsTheClose() {
    #expect(
      WhistleCloseBody.decode(closeBody(note: Self.closeNote))
        == WhistleCloseBody(reason: .resolved, note: Self.closeNote))
  }

  @Test("should close without a system line when the organisation sent no note")
  func readsACloseWithoutNote() {
    #expect(
      WhistleCloseBody.decode(closeBody(note: nil))
        == WhistleCloseBody(reason: .resolved, note: nil))
    #expect(WhistleCloseBody.decode(closeBody(note: "  ")).note == nil)
    #expect(WhistleCloseBody.decode(nil) == WhistleCloseBody(reason: nil, note: nil))
    #expect(WhistleCloseBody.decode("text") == WhistleCloseBody(reason: nil, note: nil))
  }

  @Test("should send a close and mark the conversation closed")
  func encodesTheSourceClose() throws {
    #expect(WhistleCloseBody.encoded(reason: .sourceLeft)["reason"] == "source_left")
    #expect(
      WhistleCloseBody.encoded(reason: .sourceLeft).compactText
        == (try fixtureText("body_whistle_close_source.json")))
  }

  @Test("should omit thread id and note from a source-side close")
  func encodesTheReasonAlone() {
    #expect(WhistleCloseBody.encoded(reason: .sourceLeft).keys == ["reason"])
  }

  @Test("names every close reason as the wire does, and reads an unknown one as none")
  func namesEveryCloseReason() {
    #expect(
      WhistleCloseReason.allCases.map(\.wireValue) == [
        "resolved", "no_action", "source_left", "policy", "expired",
      ])
    for reason in WhistleCloseReason.allCases {
      #expect(WhistleCloseReason(wireValue: reason.wireValue) == reason)
      #expect(
        WhistleCloseBody.decode(.object(WhistleCloseBody.encoded(reason: reason))).reason == reason)
    }
    #expect(WhistleCloseReason(wireValue: "Resolved") == nil)
    #expect(WhistleCloseReason(wireValue: "RESOLVED") == nil)
    #expect(WhistleCloseReason(wireValue: "resolved ") == nil)
    #expect(WhistleCloseReason(wireValue: "") == nil)
    #expect(WhistleCloseReason(wireValue: nil) == nil)
    #expect(WhistleCloseBody.decode(["reason": "later"]) == WhistleCloseBody(reason: nil))
  }

  @Test("reads the close fixture")
  func readsTheCloseFixture() throws {
    #expect(
      WhistleCloseBody.decode(.object(try fixtureObject("body_whistle_close.json")))
        == WhistleCloseBody(reason: .resolved, note: Self.closeNote)
    )
  }

  @Test("should read the organisation and the thread an opener close names")
  func readsTheOpenerClose() throws {
    var body = try #require(closeBody(note: Self.closeNote).objectValue)
    body["org_id"] = .string(Self.orgId)
    body["thread_did"] = .string(Self.threadDid)

    #expect(
      WhistleCloseBody.decode(.object(body))
        == WhistleCloseBody(
          reason: .resolved, note: Self.closeNote, orgId: Self.orgId, threadDid: Self.threadDid))
  }

  @Test(
    """
    should read no organisation or thread from a close that has none, or an empty or non-text one
    """)
  func readsNoOrganisationOrThread() throws {
    #expect(WhistleCloseBody.decode(closeBody(note: nil)).orgId == nil)
    #expect(WhistleCloseBody.decode(closeBody(note: nil)).threadDid == nil)
    for value: JSONValue? in [nil, "", .null, 7, ["x"]] {
      var body = try #require(closeBody(note: nil).objectValue)
      body["org_id"] = value
      body["thread_did"] = value
      let close = WhistleCloseBody.decode(.object(body))
      #expect(close.orgId == nil, "\(String(describing: value))")
      #expect(close.threadDid == nil, "\(String(describing: value))")
    }
  }

  @Test("should send the source's close to the thread DID with the reason alone")
  func encodesTheSourceCloseWithoutAnyDid() {
    // Never the opener's `org_id` and `thread_did`: those come from the organisation
    #expect(WhistleCloseBody.encoded(reason: .sourceLeft).keys == ["reason"])
  }

  @Test("names the DIDComm types of the whistle messages")
  func namesTheTypes() {
    // The open and the accept are 2.0; the close stays 1.0 (`docs/protocols/whistles.md`,
    // "Handshake messages")
    #expect(DIDCommType.whistleOpen.rawValue == "https://didcomm.org/navia-whistle/2.0/open")
    #expect(DIDCommType.whistleAccept.rawValue == "https://didcomm.org/navia-whistle/2.0/accept")
    #expect(DIDCommType.whistleClose.rawValue == "https://didcomm.org/navia-whistle/1.0/close")
    // The rebind is a 2.0 message that only ever travels inside the ratchet
    #expect(
      DIDCommType.whistleThreadRebind.rawValue
        == "https://didcomm.org/navia-whistle/2.0/thread-rebind")
    // No 1.0 open or accept is left to match
    #expect(
      !DIDCommType.allCases.map(\.rawValue).contains {
        $0.hasSuffix("/1.0/open") || $0.hasSuffix("/1.0/accept")
      })
  }

  // MARK: - thread-rebind

  /// The `rk` of the bundle below: 32 bytes of 1 and of 2 as 43 characters, a 1184-byte `kem` of
  /// 3s and `caps` 0.
  static let rebindKem = Data(repeating: 3, count: 1184)
  static let rebindBodyText =
    #"{"thread_did":"did:peer:2.Ez6LSnewthread","rk":{"ik":"AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE","otk":"AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgI","kem":"\#(Base64Url.encode(rebindKem))","caps":0}}"#

  @Test("should read the body literal of the protocol as the pipeline hands it over")
  func readsTheRebindVector() throws {
    // The inner body is JSON text; the pipeline decodes an object before a handler sees it
    let body = InboundMessageJson.bodyValue(Self.rebindBodyText)

    let rebind = try #require(WhistleRebindBody.decode(body))

    #expect(rebind.threadDid == "did:peer:2.Ez6LSnewthread")
    #expect(
      rebind.bundle
        == PeerBundle(
          ik: Data(repeating: 1, count: 32), otk: Data(repeating: 2, count: 32),
          kem: Self.rebindKem, caps: 0))
  }

  @Test("should ignore the members of a rebind body it does not know")
  func ignoresUnknownRebindMembers() throws {
    var body = try #require(InboundMessageJson.bodyValue(Self.rebindBodyText).objectValue)
    body["note"] = "later"
    body["rk"] = .object(try #require(body["rk"]?.objectValue?.with("extra", 1)))

    let rebind = try #require(WhistleRebindBody.decode(.object(body)))

    #expect(rebind.threadDid == "did:peer:2.Ez6LSnewthread")
    #expect(rebind.bundle != nil)
  }

  @Test("should read no thread DID and no bundle from a rebind that has none or a broken one")
  func readsARebindWithoutParts() throws {
    let whole = try #require(InboundMessageJson.bodyValue(Self.rebindBodyText).objectValue)

    for value: JSONValue? in [nil, "", .null, 7] {
      var body = whole
      body["thread_did"] = value
      #expect(try #require(WhistleRebindBody.decode(.object(body))).threadDid == nil)
    }
    for value: JSONValue? in [
      nil, .null, "x", ["ik": "short", "otk": "short"],
      ["ik": "AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE"],
      ["ik": 7, "otk": "AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgI"],
      // A version-1 bundle: both keys and no kem
      [
        "ik": "AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE",
        "otk": "AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgI",
      ],
    ] {
      var body = whole
      body["rk"] = value
      #expect(try #require(WhistleRebindBody.decode(.object(body))).bundle == nil)
    }
  }

  @Test("should read no rebind from a body that is not an object")
  func readsNoRebindFromText() {
    #expect(WhistleRebindBody.decode(nil) == nil)
    #expect(WhistleRebindBody.decode("just some text") == nil)
    #expect(WhistleRebindBody.decode([JSONValue.string(Self.threadDid)]) == nil)
  }

  // MARK: - The repository test's frames, as bodies

  private func acceptBody(
    autoReply: String? = nil, attachments: Bool = false, threadDid: String? = Self.threadDid
  ) -> JSONValue {
    var body = JSONObject([
      "org_id": .string(Self.orgId),
      "nonce": .string(Self.nonce),
      "thread_id": "wh_01J",
      "org_name": "Demo News",
    ])
    body["thread_did"] = threadDid.map(JSONValue.string)
    body["auto_reply"] = autoReply.map(JSONValue.string)
    if attachments {
      body["features"] = ["attachments/1"]
      body["attachments"] = [
        "send": ["image"], "receive": ["image", "voice", "file"], "max_bytes": 104_857_600,
      ]
    }
    return .object(body)
  }

  private func closeBody(note: String?) -> JSONValue {
    var body = JSONObject(["thread_id": "wh_01J", "reason": "resolved"])
    body["note"] = note.map(JSONValue.string)
    return .object(body)
  }
}
