import Foundation
import NyxFoundation
import Testing

@testable import NyxProtocol

/// The frame shapes of nyx-android's `MediatorControlClientTest` and
/// `MediatorAuthAdvertiserAttributesTest`: what each plaintext carries, member for member.
///
/// Those tests drive the Android senders with a mocked Navia and socket. What the senders do, when
/// they send, wait and give up, is the socket stream's to port; these pin the plaintexts the
/// senders hand to Navia, which `MediatorPlaintext` and `AdvertiseAttrs` build here.
struct MediatorPlaintextTests {
  private static let socketDID = "did:peer:2.EzSocketDid"
  private static let advertisedDID = "did:peer:2.Ez6LSadvertisedDid"
  private static let mediatorDID = "did:peer:2.Ez6LSmediatorDid"
  private static let nonce = "nxOV5L-Q5IU1RQVVwZqaVg"
  private static let pushRegisterType = "https://didcomm.org/navia/1.0/push-register"
  private static let peer1 = "did:peer:2.Ez6LSpeer1"
  private static let peer2 = "did:peer:2.Ez6LSpeer2"

  /// A UUID v4 in lower case, as Java's `UUID.toString()` writes it.
  private static var uuidV4: Regex<Substring> {
    /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/
  }

  private static let challenge = "yB3_hQ0xk-2pLm9Wq7TzAg"

  /// The connection AUTH with `deviceEpoch`, as text.
  private func connectionAuth(deviceEpoch: Int64?) -> String {
    MediatorPlaintext.connectionAuth(
      id: "auth-1", from: Self.socketDID, mediatorDID: Self.mediatorDID,
      challenge: Self.challenge, platform: "ios", build: 42, deviceEpoch: deviceEpoch)
  }

  @Test("the connection AUTH echoes the challenge and names this client, then the device epoch")
  func connectionAuthWithEpoch() throws {
    let text = connectionAuth(deviceEpoch: 1_700_000_000_123)

    #expect(
      text
        == #"{"id":"auth-1","from":"did:peer:2.EzSocketDid","to":["did:peer:2.Ez6LSmediatorDid"],"type":"https:\/\/didcomm.org\/navia\/1.0\/auth","body":{"challenge":"yB3_hQ0xk-2pLm9Wq7TzAg","client":{"platform":"ios","build":42},"device_epoch":1700000000123}}"#
    )
    let body = try #require(try JSONObject(parsing: text).optJSONObject("body"))
    #expect(body.optLong("device_epoch") == 1_700_000_000_123)
    #expect(body.optString("challenge") == Self.challenge)
    #expect(body.optJSONObject("client")?.optString("platform") == "ios")
    #expect(!body.has("message"))
  }

  @Test("the connection AUTH leaves the device epoch out when the install never restored")
  func connectionAuthWithoutEpoch() throws {
    let text = connectionAuth(deviceEpoch: nil)

    #expect(
      text
        == #"{"id":"auth-1","from":"did:peer:2.EzSocketDid","to":["did:peer:2.Ez6LSmediatorDid"],"type":"https:\/\/didcomm.org\/navia\/1.0\/auth","body":{"challenge":"yB3_hQ0xk-2pLm9Wq7TzAg","client":{"platform":"ios","build":42}}}"#
    )
    let body = try #require(try JSONObject(parsing: text).optJSONObject("body"))
    #expect(!body.has("device_epoch"))
  }

  @Test("an onion AUTH names the main account and carries the proof, after the epoch")
  func connectionAuthOnion() {
    let text = MediatorPlaintext.connectionAuth(
      id: "auth-1", from: Self.socketDID, mediatorDID: Self.mediatorDID,
      challenge: Self.challenge, platform: "ios", build: 42, deviceEpoch: 7, onionProof: 1_234)

    #expect(
      text
        == #"{"id":"auth-1","from":"did:peer:2.EzSocketDid","to":["did:peer:2.Ez6LSmediatorDid"],"type":"https:\/\/didcomm.org\/navia\/1.0\/auth","body":{"challenge":"yB3_hQ0xk-2pLm9Wq7TzAg","client":{"platform":"ios","build":42},"device_epoch":7,"account":"main","pow":{"n":1234}}}"#
    )
  }

  @Test("the connection AUTH names the iOS platform the mediator keys min_client by")
  func clientPlatformIsIOS() {
    #expect(MediatorPlaintext.clientPlatform == "ios")
  }

  @Test("the connection AUTH writes an epoch past 2^53 as the integer it is")
  func connectionAuthWithLargeEpoch() throws {
    let text = connectionAuth(deviceEpoch: Int64.max)

    #expect(text.contains(#""device_epoch":9223372036854775807"#))
  }

  /// The control plaintext of `members` of `type`, from `from`, read back.
  private func control(
    _ type: String,
    members: JSONObject,
    from: String = socketDID,
    id: String = WireLimits.newID()
  ) throws -> JSONObject {
    let plaintext = try #require(
      MediatorPlaintext.control(
        type: type,
        session: Self.nonce,
        members: members,
        id: id,
        from: from,
        mediatorDID: Self.mediatorDID
      )
    )
    return try JSONObject(parsing: plaintext)
  }

  /// The body of a control frame, each array as its elements.
  private func bodyOf(_ frame: JSONObject) -> [String: [JSONValue?]] {
    guard let body = frame.optJSONObject("body") else { return [:] }
    var members: [String: [JSONValue?]] = [:]
    for key in body.keys {
      if case .array(let array) = body.opt(key) {
        members[key] = (0..<array.count).map { array[$0] }
      } else {
        members[key] = [body.opt(key)]
      }
    }
    return members
  }

  /// The advertise of `attrs` from the advertised DID on a `push/1` connection, read back.
  private func advertise(_ attrs: AdvertiseAttrs, backgroundDeliveryOn: Bool = true) throws
    -> JSONObject
  {
    try control(
      MediatorPlaintext.typeAuth,
      members: attrs.members(backgroundDeliveryOn: backgroundDeliveryOn),
      from: Self.advertisedDID
    )
  }

  // MARK: - MediatorControlClientTest

  @Test(
    "should pack on an open Navia, from the socket DID to the mediator, the type, a UUID v4 id and the members with the session"
  )
  func packsControlFrame() throws {
    var members = JSONObject()
    members.put("token", "fcm-token")
    members.put("wakes", JSONArray(["message"]))

    let message = try control(Self.pushRegisterType, members: members)

    #expect(message.optString("type") == Self.pushRegisterType)
    #expect(message.optString("from") == Self.socketDID)
    #expect(message.optJSONArray("to")?.optString(0) == Self.mediatorDID)
    #expect(message.optJSONArray("to")?.count == 1)
    #expect(message.optString("id").wholeMatch(of: Self.uuidV4) != nil)
    let body = try #require(message.optJSONObject("body"))
    #expect(body.optString("session") == Self.nonce)
    #expect(body.optString("token") == "fcm-token")
    #expect(body.optJSONArray("wakes")?.optString(0) == "message")
    #expect(Set(body.keys) == ["session", "token", "wakes"])
  }

  @Test(
    "should set the connection's nonce over any session the members carry, and leave the members as they were"
  )
  func setsNonceOverMembersSession() throws {
    var members = JSONObject()
    members.put("session", "a-stale-nonce")

    let message = try control(Self.pushRegisterType, members: members)

    #expect(message.optJSONObject("body")?.optString("session") == Self.nonce)
    #expect(members.optString("session") == "a-stale-nonce")
  }

  @Test("should pack from the DID it is given, without reading the socket DID")
  func packsFromGivenDID() throws {
    let message = try control(
      Self.pushRegisterType, members: JSONObject(), from: Self.advertisedDID)

    #expect(message.optString("from") == Self.advertisedDID)
  }

  @Test("should mint a fresh id for every attempt and use the caller's id when one is given")
  func mintsFreshIDs() throws {
    let first = try control(Self.pushRegisterType, members: JSONObject())
    let second = try control(Self.pushRegisterType, members: JSONObject())
    let third = try control(Self.pushRegisterType, members: JSONObject(), id: "relay-1")

    #expect(first.optString("id") != second.optString("id"))
    #expect(third.optString("id") == "relay-1")
  }

  @Test("should report whether the current connection lists a feature")
  func connectionListsFeature() {
    // The client reads the current connection; here the connection itself is asked
    let withoutSession = MediatorConnection(id: 1, session: nil)
    let withPush = MediatorConnection(
      id: 2,
      session: MediatorSession(nonce: Self.nonce, features: [.push])
    )

    #expect(!withoutSession.lists(.push))
    #expect(withPush.lists(.push))
    #expect(!withPush.lists(.blob))
  }

  @Test("should throw nothing, and pack and write nothing, when the message cannot be built")
  func buildsNothingFromUnwritableMembers() throws {
    // org.json reads a NaN in an array and cannot write it back, so the members have no text
    let members = try JSONObject(parsing: #"{"value":[NaN]}"#)

    let plaintext = MediatorPlaintext.control(
      type: Self.pushRegisterType,
      session: Self.nonce,
      members: members,
      id: "req-1",
      from: Self.socketDID,
      mediatorDID: Self.mediatorDID
    )

    #expect(plaintext == nil)
  }

  // MARK: - MediatorAuthAdvertiserAttributesTest

  @Test(
    "on a push connection an advertise is a control frame from the advertised DID with session, class and wake"
  )
  func pushAdvertiseFrame() throws {
    let frame = try advertise(.of(.connection))

    #expect(frame.optString("type") == "https://didcomm.org/navia/1.0/auth")
    #expect(frame.optString("from") == Self.advertisedDID)
    #expect(
      bodyOf(frame) == [
        "session": [.string(Self.nonce)], "class": [.string("connection")],
        "wake": [.string("message")],
      ]
    )
  }

  @Test("a muted DID is advertised with its class and an empty wake")
  func mutedAdvertise() throws {
    let frame = try advertise(.of(.chat, muted: true))

    #expect(
      bodyOf(frame) == ["session": [.string(Self.nonce)], "class": [.string("chat")], "wake": []])
  }

  @Test("the closing advertise carries an empty wake and no class")
  func closingAdvertise() throws {
    let frame = try advertise(.closing)

    #expect(bodyOf(frame) == ["session": [.string(Self.nonce)], "wake": []])
  }

  @Test("with background delivery off every wake is empty and the class stays")
  func backgroundDeliveryOffAdvertise() throws {
    for didClass in DidClass.allCases {
      let frame = try advertise(.of(didClass), backgroundDeliveryOn: false)

      #expect(
        bodyOf(frame) == [
          "session": [.string(Self.nonce)], "class": [.string(didClass.rawValue)], "wake": [],
        ]
      )
    }
  }

  @Test("with call listed beside push an advertise still carries no call, call_auth or ring")
  func advertiseCarriesNoCallMembers() throws {
    let frame = try advertise(.of(.chat))

    #expect(Set(bodyOf(frame).keys) == ["session", "class", "wake"])
    #expect(!(frame.serialized() ?? "").contains("ring"))
  }

  @Test("the closing advertise on a call-listing connection drops the call, with and without push")
  func closingAdvertiseDropsTheCall() throws {
    for pushListed in [true, false] {
      let members = AdvertiseAttrs.closing.members(
        backgroundDeliveryOn: true, callListed: true, pushListed: pushListed)
      let frame = try control(
        MediatorPlaintext.typeAuth, members: members, from: Self.advertisedDID)
      #expect(Set(bodyOf(frame).keys).contains("call"))
      #expect(!(frame.serialized() ?? "").contains("call_auth"))
      #expect(Set(bodyOf(frame).keys).contains("wake") == pushListed)
    }
  }

  @Test(
    "a callable DID advertises call and the verifier as call_auth, and no peer DID, without push/1")
  func callMembersWithoutPush() throws {
    let verifier = Data(repeating: 0xAB, count: 32)
    let attrs = AdvertiseAttrs.of(.chat).callable(peer: "did:peer:theirs")
    let members = attrs.members(
      backgroundDeliveryOn: true, callListed: true, callVerifier: verifier, pushListed: false)
    let frame = try control(MediatorPlaintext.typeAuth, members: members, from: Self.advertisedDID)

    #expect(Set(bodyOf(frame).keys) == ["session", "call", "call_auth"])
    #expect(frame.optJSONObject("body")?.optString("call_auth") == Base64Url.encode(verifier))
    #expect(!(frame.serialized() ?? "").contains("did:peer:theirs"))
  }

  @Test("a callable DID with no verifier advertises call false, and no ring")
  func noVerifierIsNotCallable() throws {
    let attrs = AdvertiseAttrs.of(.chat).callable(peer: "did:peer:theirs")
    let members = attrs.members(backgroundDeliveryOn: true, callListed: true)
    let frame = try control(MediatorPlaintext.typeAuth, members: members, from: Self.advertisedDID)

    #expect(frame.optJSONObject("body")?["call"] == .bool(false))
    #expect(!(frame.serialized() ?? "").contains("call_auth"))
    #expect(!(frame.serialized() ?? "").contains("ring"))
  }

  @Test("a call-auth carries the verifier in base64url, or null to clear it")
  func callAuthMembers() throws {
    let verifier = Data((0..<32).map { UInt8($0) })

    let set = try control(
      MediatorPlaintext.typeCallAuth,
      members: MediatorPlaintext.callAuthMembers(verifier: verifier), from: Self.advertisedDID)
    let cleared = try control(
      MediatorPlaintext.typeCallAuth,
      members: MediatorPlaintext.callAuthMembers(verifier: nil), from: Self.advertisedDID)

    #expect(set.optJSONObject("body")?.optString("call_auth") == Base64Url.encode(verifier))
    #expect(cleared.optJSONObject("body")?["call_auth"] == .null)
  }

  @Test("a DID muted for always is callable but asks for no ring, and an unmuted one asks for it")
  func mutedDidAsksForNoRing() {
    let muted = AdvertiseAttrs.of(.chat, muted: true).callable(peer: "did:peer:theirs")
    let open = AdvertiseAttrs.of(.chat).callable(peer: "did:peer:theirs")

    #expect(muted.wake.isEmpty)
    #expect(muted.callPeer == "did:peer:theirs")
    #expect(open.wake == [.message, .ring])
  }
}
