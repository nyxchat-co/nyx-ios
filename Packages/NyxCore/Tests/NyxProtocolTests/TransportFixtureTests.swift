import Foundation
import NyxFoundation
import Testing

@testable import NyxProtocol

/// The transport types against the fixtures nyx-android's own code produced
/// (`scripts/fixtures/transport/generate.sh`): for every input, what the Android type returned,
/// byte for byte (`TransportFixture.sameBytes(_:_:)`).
struct TransportFixtureTests {
  // MARK: - MediatorEnvelope

  struct EnvelopeFixture: Decodable {
    struct Frame: Decodable {
      let frame: String
      let lane: String
      let deliveryId: String?
      let payload: String
      let redeliveryKey: String
      let hasJsonMember: Bool
      let isQueuedShape: Bool
    }

    struct AckBody: Decodable {
      let body: String
      let ids: [String]
    }

    struct AckTarget: Decodable {
      let deliveryId: String?
      let innerMessageId: String
      let target: String
      let deliveryTarget: String?
    }

    let frames: [Frame]
    let ackBodies: [AckBody]
    let ackTargets: [AckTarget]
  }

  @Test("should split every frame as nyx-android's MediatorEnvelope does")
  func envelopeFrames() throws {
    let fixture = try TransportFixture.load(
      "mediator_envelope_fixture.json",
      as: EnvelopeFixture.self
    )
    #expect(fixture.frames.count > 100)
    for expected in fixture.frames {
      let inbound = MediatorEnvelope.parse(expected.frame)
      let lane = MediatorEnvelope.lane(expected.frame)
      #expect((lane == .control ? "CONTROL" : "MAIN") == expected.lane, "lane: \(expected.frame)")
      #expect(
        TransportFixture.sameBytes(inbound.deliveryID, expected.deliveryId),
        "deliveryId: \(expected.frame)")
      #expect(
        TransportFixture.sameBytes(inbound.payload, expected.payload), "payload: \(expected.frame)")
      #expect(
        TransportFixture.sameBytes(inbound.redeliveryKey, expected.redeliveryKey),
        "key: \(expected.frame)")
      #expect(inbound.hasJSONMember == expected.hasJsonMember, "json: \(expected.frame)")
      #expect(inbound.isQueuedShape == expected.isQueuedShape, "queued: \(expected.frame)")
    }
  }

  @Test("should read every ACK body's ids as nyx-android's MediatorEnvelope does")
  func envelopeAckBodies() throws {
    let fixture = try TransportFixture.load(
      "mediator_envelope_fixture.json",
      as: EnvelopeFixture.self
    )
    #expect(!fixture.ackBodies.isEmpty)
    for expected in fixture.ackBodies {
      #expect(
        TransportFixture.sameBytes(MediatorEnvelope.ackIDs(expected.body), expected.ids),
        "\(expected.body)")
    }
    for expected in fixture.ackTargets {
      #expect(
        TransportFixture.sameBytes(
          MediatorEnvelope.ackTarget(
            deliveryID: expected.deliveryId,
            innerMessageID: expected.innerMessageId
          ),
          expected.target
        )
      )
      #expect(
        TransportFixture.sameBytes(
          MediatorEnvelope.ackTarget(deliveryID: expected.deliveryId),
          expected.deliveryTarget
        )
      )
    }
  }

  // MARK: - InboundMessageJson

  struct InboundFixture: Decodable {
    struct BodyValue: Decodable {
      let raw: String
      let kind: String
      let text: String?
    }

    struct Document: Decodable {
      let id: String
      let type: String
      let from: String?
      let to: [String]
      let body: String
      let bodyKind: String
      let bodyBytes: Int
      let rendered: String
    }

    struct BodySize: Decodable {
      let document: String
      let bodyBytes: Int?
    }

    let bodyValues: [BodyValue]
    let documents: [Document]
    let bodySizes: [BodySize]
  }

  @Test("should decode every body and build every document as nyx-android's InboundMessageJson")
  func inboundDocuments() throws {
    let fixture = try TransportFixture.load(
      "inbound_message_json_fixture.json",
      as: InboundFixture.self
    )
    #expect(!fixture.bodyValues.isEmpty && !fixture.documents.isEmpty)
    for expected in fixture.bodyValues {
      let value = InboundMessageJson.bodyValue(expected.raw)
      #expect(TransportFixture.kind(of: value) == expected.kind, "kind: \(expected.raw)")
      let text: String? =
        switch value {
        case .string(let text): text
        case .object(let object): object.serialized()
        case .array(let array): array.serialized()
        default: "unexpected"
        }
      #expect(TransportFixture.sameBytes(text, expected.text), "text: \(expected.raw)")
    }
    for expected in fixture.documents {
      let document = InboundMessageJson.build(
        id: expected.id,
        type: expected.type,
        from: expected.from,
        to: expected.to,
        body: expected.body
      )
      #expect(TransportFixture.kind(of: document.opt("body")) == expected.bodyKind)
      #expect(InboundBodySize.of(document) == expected.bodyBytes, "size: \(expected.body)")
      #expect(
        TransportFixture.sameBytes(InboundMessageJson.render(document), expected.rendered),
        "render: \(expected.body)"
      )
    }
  }

  @Test("should read every body size as nyx-android's InboundBodySize does")
  func inboundBodySizes() throws {
    let fixture = try TransportFixture.load(
      "inbound_message_json_fixture.json",
      as: InboundFixture.self
    )
    #expect(!fixture.bodySizes.isEmpty)
    for expected in fixture.bodySizes {
      let document = try JSONObject(parsing: expected.document)
      #expect(InboundBodySize.of(document) == expected.bodyBytes, "\(expected.document)")
    }
  }

  // MARK: - MediatorDirectFrame

  struct DirectFrameFixture: Decodable {
    struct Session: Decodable {
      let nonce: String
      let features: [String]
      let minClient: Int64
      let recommendedClient: Int64?
      let latestClient: Int64?
    }

    struct SessionCase: Decodable {
      let body: String
      let session: Session?
    }

    struct NackCase: Decodable {
      let body: String
      let ids: [String]
      let code: String
      let retryAfterSeconds: Int64?
    }

    struct RequestIDCase: Decodable {
      let body: String
      let requestId: String?
    }

    struct HelloCase: Decodable {
      let frame: String
      let challenge: String?
    }

    let sessions: [SessionCase]
    let nacks: [NackCase]
    let requestIds: [RequestIDCase]
    let hellos: [HelloCase]
  }

  @Test("should read every direct frame body as nyx-android's MediatorDirectFrame does")
  func directFrames() throws {
    let fixture = try TransportFixture.load(
      "mediator_direct_frame_fixture.json",
      as: DirectFrameFixture.self
    )
    #expect(!fixture.sessions.isEmpty && !fixture.nacks.isEmpty && !fixture.requestIds.isEmpty)
    for expected in fixture.sessions {
      let session = MediatorDirectFrame.sessionOf(expected.body)
      #expect(
        TransportFixture.sameBytes(session?.nonce, expected.session?.nonce),
        "nonce: \(expected.body)")
      let features = MediatorFeature.allCases.filter { session?.features.contains($0) == true }
      #expect(
        TransportFixture.sameBytes(features.map(\.rawValue), expected.session?.features ?? []),
        "features: \(expected.body)"
      )
      #expect(
        (session?.minClient ?? 0) == (expected.session?.minClient ?? 0),
        "min_client: \(expected.body)")
      #expect(
        (session?.recommendedClient ?? 0) == (expected.session?.recommendedClient ?? 0),
        "recommended_client: \(expected.body)")
      #expect(
        (session?.latestClient ?? 0) == (expected.session?.latestClient ?? 0),
        "latest_client: \(expected.body)")
    }
    #expect(!fixture.hellos.isEmpty)
    for expected in fixture.hellos {
      #expect(
        TransportFixture.sameBytes(
          MediatorDirectFrame.helloChallengeOf(expected.frame), expected.challenge),
        "hello: \(expected.frame.prefix(80))")
    }
    for expected in fixture.nacks {
      let nack = MediatorDirectFrame.nackOf(expected.body)
      #expect(TransportFixture.sameBytes(nack.ids, expected.ids), "ids: \(expected.body)")
      #expect(
        TransportFixture.sameBytes(nack.code.rawValue, expected.code), "code: \(expected.body)")
      #expect(nack.retryAfterSeconds == expected.retryAfterSeconds, "retry: \(expected.body)")
    }
    for expected in fixture.requestIds {
      #expect(
        TransportFixture.sameBytes(
          MediatorDirectFrame.requestIDOf(expected.body), expected.requestId))
    }
  }

  // MARK: - Plaintexts

  struct PlaintextFixture: Decodable {
    struct Auth: Decodable {
      let id: String
      let from: String
      let challenge: String
      let platform: String
      let build: Int64
      let deviceEpoch: Int64?
      let plaintext: String
    }

    struct Ack: Decodable {
      let id: String
      let from: String
      let ids: [String]
      let plaintext: String
    }

    struct Members: Decodable {
      let didClass: String?
      let wake: [String]
      let backgroundDeliveryOn: Bool
      let members: String
    }

    struct Control: Decodable {
      let type: String
      let nonce: String
      let members: String
      let id: String
      let from: String
      let plaintext: String?
    }

    let mediatorDid: String
    let connectionAuth: [Auth]
    let ack: [Ack]
    let advertiseMembers: [Members]
    let control: [Control]
  }

  @Test("should write every plaintext byte for byte as nyx-android writes it")
  func plaintexts() throws {
    let fixture = try TransportFixture.load(
      "mediator_plaintext_fixture.json",
      as: PlaintextFixture.self
    )
    let mediator = fixture.mediatorDid
    #expect(!fixture.connectionAuth.isEmpty && !fixture.control.isEmpty)
    for expected in fixture.connectionAuth {
      #expect(
        TransportFixture.sameBytes(
          MediatorPlaintext.connectionAuth(
            id: expected.id, from: expected.from, mediatorDID: mediator,
            challenge: expected.challenge, platform: expected.platform, build: expected.build,
            deviceEpoch: expected.deviceEpoch),
          expected.plaintext
        )
      )
    }
    for expected in fixture.ack {
      #expect(
        TransportFixture.sameBytes(
          MediatorPlaintext.ack(
            id: expected.id,
            from: expected.from,
            ids: expected.ids,
            mediatorDID: mediator
          ),
          expected.plaintext
        )
      )
    }
    for expected in fixture.advertiseMembers {
      let attrs = AdvertiseAttrs(
        didClass: expected.didClass.flatMap(DidClass.init(rawValue:)),
        wake: Set(expected.wake.compactMap(WakeType.init(rawValue:)))
      )
      #expect(
        TransportFixture.sameBytes(
          attrs.members(backgroundDeliveryOn: expected.backgroundDeliveryOn).serialized(),
          expected.members
        )
      )
    }
    for expected in fixture.control {
      let members = try JSONObject(parsing: expected.members)
      let plaintext = MediatorPlaintext.control(
        type: expected.type,
        session: expected.nonce,
        members: members,
        id: expected.id,
        from: expected.from,
        mediatorDID: mediator
      )
      #expect(TransportFixture.sameBytes(plaintext, expected.plaintext), "\(expected.members)")
    }
  }

  // MARK: - Wire limits

  struct WireLimitsFixture: Decodable {
    struct TooLarge: Decodable {
      let frameBytes: Int64
      let limitBytes: Int64
      let message: String
    }

    struct Size: Decodable {
      let text: String
      let utf8Size: Int
    }

    struct Nul: Decodable {
      let text: String
      let withoutNul: String
    }

    let frameTooLarge: [TooLarge]
    let utf8Size: [Size]
    let withoutNul: [Nul]
  }

  @Test("should word, measure and strip as nyx-android does")
  func wireLimits() throws {
    let fixture = try TransportFixture.load("wire_limits_fixture.json", as: WireLimitsFixture.self)
    #expect(!fixture.frameTooLarge.isEmpty && !fixture.withoutNul.isEmpty)
    for expected in fixture.frameTooLarge {
      let refused = FrameTooLargeError(
        frameBytes: expected.frameBytes,
        limitBytes: expected.limitBytes
      )
      #expect(TransportFixture.sameBytes(refused.message, expected.message))
    }
    for expected in fixture.utf8Size {
      // The size FrameBudget and InboundMessageJson measure, okio's utf8Size on Android
      #expect(expected.text.utf8.count == expected.utf8Size, "\(expected.text)")
      #expect(throws: Never.self) {
        try FrameBudget.check(expected.text, limitBytes: expected.utf8Size)
      }
      if expected.utf8Size > 0 {
        #expect(throws: FrameTooLargeError.self) {
          try FrameBudget.check(expected.text, limitBytes: expected.utf8Size - 1)
        }
      }
    }
    for expected in fixture.withoutNul {
      #expect(TransportFixture.sameBytes(WireLimits.withoutNul(expected.text), expected.withoutNul))
    }
  }
}
