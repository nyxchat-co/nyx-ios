import Testing

@testable import NyxProtocol

/// `PeerFeaturesCodec` against the body rules of `docs/protocols/attachments.md`, "Capabilities:
/// `features`": the port of nyx-android's `PeerFeaturesCodecTest`, case for case, under its test
/// names.
///
/// Android's expected texts are `org.json`'s, which writes `/` as `\/`; here they are the compact
/// text the codec hands to Navia, with `/` as it is. Both are the same JSON value, which Navia
/// packs as the same bytes.
struct PeerFeaturesCodecTests {
  /// `PeerFeaturesCodecTest.EXAMPLE_BODY`, which `body_features_example.json` holds byte for byte.
  static let exampleBody =
    #"{"features":["attachments/1"]"# + #","attachments":{"send":["image","video","voice","file"]"#
    + #","receive":["image","video","voice","file"],"max_bytes":104857600}}"#

  // MARK: - The happy path

  @Test("should read the example body of attachments md")
  func readsTheExample() throws {
    // Given
    let body = try JSONObject.parseStrict(Self.exampleBody)

    // When
    let result = PeerFeaturesCodec.parse(body)

    // Then
    let all = Set(AttachmentKind.allCases)
    #expect(
      result
        == .valid(
          PeerFeatures(
            features: [PeerFeatures.attachments1],
            attachments: AttachmentCapabilities(send: all, receive: all, maxBytes: 104_857_600)
          )
        )
    )
  }

  @Test("should accept an empty features list")
  func acceptsAnEmptyList() throws {
    let result = PeerFeaturesCodec.parse(
      try JSONObject.parseStrict(#"{"features":[]}"#))

    #expect(result == .valid(PeerFeatures(features: [])))
  }

  @Test("should ignore unknown members of the body and of attachments")
  func ignoresUnknownMembers() throws {
    let body = try JSONObject.parseStrict(
      #"{"features":["attachments/1","later/2"],"v":9"#
        + #","attachments":{"send":[],"receive":["image"],"max_bytes":5,"extra":true}}"#
    )

    let result = PeerFeaturesCodec.parse(body)

    #expect(
      result
        == .valid(
          PeerFeatures(
            features: ["attachments/1", "later/2"],
            attachments: AttachmentCapabilities(send: [], receive: [.image], maxBytes: 5)
          )
        )
    )
  }

  @Test("should ignore a kind name it does not know and keep the rest")
  func ignoresUnknownKinds() throws {
    let body = try JSONObject.parseStrict(
      #"{"features":["attachments/1"]"# + #","attachments":{"send":["hologram"]"#
        + #","receive":["image","hologram"],"max_bytes":5}}"#
    )

    let features = try valid(PeerFeaturesCodec.parse(body))

    #expect(features.attachments?.send == [])
    #expect(features.attachments?.receive == [.image])
  }

  @Test("should ignore an attachments member when attachments 1 is not listed")
  func ignoresAttachmentsWhenNotListed() throws {
    let body = try JSONObject.parseStrict(#"{"features":[],"attachments":"not even an object"}"#)

    let result = PeerFeaturesCodec.parse(body)

    #expect(result == .valid(PeerFeatures(features: [])))
  }

  @Test("should accept a max_bytes above the largest padded size, to be clamped where it is used")
  func acceptsALargeMaxBytes() throws {
    let body = try JSONObject.parseStrict(
      #"{"features":["attachments/1"]"#
        + #","attachments":{"send":[],"receive":["file"],"max_bytes":9007199254740993}}"#
    )

    let features = try valid(PeerFeaturesCodec.parse(body))

    #expect(features.attachments?.maxBytes == 9_007_199_254_740_993)
  }

  // MARK: - Features

  @Test("should accept 32 names and refuse 33")
  func holdsTheNameCount() {
    #expect(isValid(PeerFeaturesCodec.parse(withNames(32))))
    #expect(PeerFeaturesCodec.parse(withNames(33)) == .invalid(.features))
  }

  @Test("should accept a name of 32 characters and refuse one of 33 or an empty one")
  func holdsTheNameLength() {
    #expect(
      isValid(PeerFeaturesCodec.parse(withName(String(repeating: "a", count: 32)))))
    #expect(
      PeerFeaturesCodec.parse(withName(String(repeating: "a", count: 33)))
        == .invalid(.name)
    )
    #expect(PeerFeaturesCodec.parse(withName("")) == .invalid(.name))
  }

  @Test("should count a name in characters, not in UTF-16 units")
  func countsNameScalars() {
    // 32 characters outside the Basic Multilingual Plane are 64 UTF-16 units
    #expect(
      isValid(PeerFeaturesCodec.parse(withName(String(repeating: "😀", count: 32)))))
  }

  @Test("should refuse a features entry that is not a string")
  func refusesANonStringName() throws {
    let body = try JSONObject.parseStrict(#"{"features":["attachments/1",7]}"#)

    #expect(PeerFeaturesCodec.parse(body) == .invalid(.name))
  }

  @Test("should refuse a body with no features member, or one that is not an array")
  func refusesAMissingFeaturesList() throws {
    #expect(
      PeerFeaturesCodec.parse(try JSONObject.parseStrict(#"{"v":1}"#))
        == .invalid(.features))
    #expect(
      PeerFeaturesCodec.parse(try JSONObject.parseStrict(#"{"features":null}"#))
        == .invalid(.features)
    )
    #expect(
      PeerFeaturesCodec.parse(
        try JSONObject.parseStrict(#"{"features":"attachments/1"}"#))
        == .invalid(.features)
    )
  }

  // MARK: - Attachments

  @Test("should refuse attachments 1 listed without an attachments object")
  func refusesAMissingAttachmentsObject() throws {
    #expect(
      PeerFeaturesCodec.parse(
        try JSONObject.parseStrict(#"{"features":["attachments/1"]}"#))
        == .invalid(.attachments)
    )
    #expect(
      PeerFeaturesCodec.parse(
        try JSONObject.parseStrict(#"{"features":["attachments/1"],"attachments":[]}"#)
      ) == .invalid(.attachments)
    )
  }

  @Test("should refuse a send or receive list that is missing or holds a non-string")
  func refusesBadKindLists() throws {
    #expect(
      PeerFeaturesCodec.parse(
        try JSONObject.parseStrict(
          #"{"features":["attachments/1"]"#
            + #","attachments":{"receive":["image"],"max_bytes":1}}"#
        )
      ) == .invalid(.kinds)
    )
    #expect(
      PeerFeaturesCodec.parse(
        try JSONObject.parseStrict(
          #"{"features":["attachments/1"]"#
            + #","attachments":{"send":[],"receive":["image",1],"max_bytes":1}}"#
        )
      ) == .invalid(.kinds)
    )
  }

  @Test(
    "should refuse a max_bytes that is missing, negative, fractional or a string",
    arguments: [
      "", #","max_bytes":-1"#, #","max_bytes":1.5"#, #","max_bytes":"5""#, #","max_bytes":1e3"#,
    ]
  )
  func refusesABadMaxBytes(member: String) throws {
    let body = try JSONObject.parseStrict(
      #"{"features":["attachments/1"]"# + #","attachments":{"send":[],"receive":[]\#(member)}}"#
    )

    #expect(PeerFeaturesCodec.parse(body) == .invalid(.maxBytes))
  }

  // MARK: - iOS additions

  @Test("reads the example fixture, whose text is Android's literal")
  func readsTheExampleFixture() throws {
    let text = try fixtureText("body_features_example.json")

    #expect(text == Self.exampleBody)
    #expect(
      PeerFeaturesCodec.parse(try JSONObject.parseStrict(text))
        == .valid(
          PeerFeatures(
            features: [PeerFeatures.attachments1],
            attachments: AttachmentCapabilities(
              send: Set(AttachmentKind.allCases),
              receive: Set(AttachmentKind.allCases),
              maxBytes: 104_857_600
            )
          )
        )
    )
  }

  @Test("keeps the names in the order listed, each once, and compares them as a set")
  func keepsNameOrder() {
    let features = PeerFeatures(features: ["b/1", "a/1", "b/1"])

    #expect(features.features == ["b/1", "a/1"])
    #expect(features == PeerFeatures(features: ["a/1", "b/1"]))
    #expect(!features.supportsAttachments)
  }

  #if os(macOS)
    @Test("stops the process on a value whose attachments do not match its names")
    func trapsOnMismatchedAttachments() async {
      await #expect(processExitsWith: .failure) {
        _ = PeerFeatures(features: [PeerFeatures.attachments1])
      }
      await #expect(processExitsWith: .failure) {
        _ = PeerFeatures(
          features: [],
          attachments: AttachmentCapabilities(send: [], receive: [], maxBytes: 0)
        )
      }
    }
  #endif

  // MARK: - Fixtures

  private func withNames(_ count: Int) -> JSONObject {
    JSONObject(["features": .array(JSONArray((1...count).map { "n/\($0)" }))])
  }

  private func withName(_ name: String) -> JSONObject {
    JSONObject(["features": [.string(name)]])
  }

  private func isValid(_ result: PeerFeaturesParseResult) -> Bool {
    if case .valid = result { true } else { false }
  }

  private func valid(
    _ result: PeerFeaturesParseResult,
    sourceLocation: SourceLocation = #_sourceLocation
  ) throws -> PeerFeatures {
    guard case .valid(let features) = result else {
      Issue.record("expected valid features, got \(result)", sourceLocation: sourceLocation)
      throw StopTest()
    }
    return features
  }
}
