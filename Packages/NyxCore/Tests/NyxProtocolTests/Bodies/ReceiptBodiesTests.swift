import Testing

@testable import NyxProtocol

/// `DeliveredBody`: the id-reading cases of nyx-android's `IncomingDeliveredReceiptHandlerTest`,
/// under its test names and with its JSON (`receipt`), which `body_delivered.json` holds.
struct DeliveredBodyTests {
  static let messageId = "message-uuid-1"
  static let otherMessageId = "message-uuid-2"

  @Test("should confirm every id a batched receipt carries")
  func readsEveryId() {
    #expect(
      DeliveredBody.decode(receipt([Self.messageId, Self.otherMessageId])).ids == [
        Self.messageId, Self.otherMessageId,
      ])
  }

  @Test("skips a hole that org.json reads in the ids array, as Android's opt(i) as? String")
  func skipsAHoleInTheIds() throws {
    let body = try JSONObject(parsing: "{\"ids\":[,\"\(Self.messageId)\"]}")
    #expect(DeliveredBody.decode(.object(body)).ids == [Self.messageId])
  }

  @Test(
    "should ignore a receipt whose body is not an object or carries no ids array",
    arguments: [
      JSONValue?.some("not-an-object"), nil, ["note": "oops"], ["ids": "message-uuid-1"],
    ])
  func readsNoIdsWithoutAnIdsArray(body: JSONValue?) {
    #expect(DeliveredBody.decode(body).ids.isEmpty)
  }

  @Test("should apply at most 256 ids from one receipt")
  func capsTheIds() {
    let ids = (0..<300).map { "flood-id-\($0)" }

    let read = DeliveredBody.decode(receipt(ids)).ids

    #expect(read == Array(ids.prefix(256)))
    #expect(!read.contains("flood-id-256"))
    #expect(!read.contains("flood-id-299"))
  }

  @Test("should look a repeated id up only once")
  func readsARepeatedIdOnce() {
    #expect(
      DeliveredBody.decode(receipt([Self.messageId, Self.messageId, Self.messageId])).ids == [
        Self.messageId
      ])
  }

  @Test("should skip receipt ids outside section 2 and apply the rest")
  func skipsIdsOutsideTheRule() {
    let ids = [
      "", String(repeating: "a", count: 129), "has space", "ümlaut", "nul\u{0}", "del\u{7F}",
      Self.messageId,
    ]

    #expect(DeliveredBody.decode(receipt(ids)).ids == [Self.messageId])
  }

  @Test("should still apply valid ids that follow more than 256 invalid ones")
  func filtersBeforeTheCap() {
    let ids = (0..<300).map { "bad id \($0)" } + [Self.messageId]

    #expect(DeliveredBody.decode(receipt(ids)).ids == [Self.messageId])
  }

  @Test("should apply a receipt id of 128 printable ASCII characters")
  func readsTheLongestId() {
    let longest = String(repeating: "~", count: 128)

    #expect(DeliveredBody.decode(receipt([longest])).ids == [longest])
  }

  @Test("caps the ids before it drops the repeats, as the handler does")
  func capsBeforeDroppingRepeats() {
    let ids = Array(repeating: Self.messageId, count: 256) + [Self.otherMessageId]

    #expect(DeliveredBody.decode(receipt(ids)).ids == [Self.messageId])
  }

  @Test("reads an entry that is not a string as optString does")
  func readsEntriesAsOptString() {
    let body: JSONValue = ["ids": [7, .null, true, .double(1.5), ["a": 1], [1]]]

    #expect(DeliveredBody.decode(body).ids == ["7", "null", "true", "1.5", #"{"a":1}"#, "[1]"])
  }

  @Test("sends the ids as the fixture holds them, and reads them back")
  func roundTripsTheFixture() throws {
    let text = try fixtureText("body_delivered.json")

    #expect(
      DeliveredBody(ids: [Self.messageId, Self.otherMessageId]).encoded().compactText == text)
    #expect(
      DeliveredBody.decode(.object(try JSONObject.parseStrict(text))).ids == [
        Self.messageId, Self.otherMessageId,
      ])
  }

  private func receipt(_ ids: [String]) -> JSONValue {
    ["ids": .array(JSONArray(ids))]
  }
}

/// `FetchStatusBody`: the body-level cases of nyx-android's `IncomingFetchStatusHandlerTest`, under
/// its test names and with its JSON (`fetchStatus`), which `body_fetch_status.json` holds.
struct FetchStatusBodyTests {
  static let sentId = "828bf428-6dd5-4a16-9028-812b700303b2"

  @Test("should apply each item's status to a message this device sent in the thread")
  func readsEveryStatus() {
    let body = fetchStatus(items: [(0, "fetched"), (1, "refused"), (2, "expired"), (3, "corrupt")])

    #expect(
      FetchStatusBody.decode(body)
        == FetchStatusBody(
          messageId: Self.sentId, statuses: [0: .fetched, 1: .refused, 2: .expired, 3: .corrupt])
    )
  }

  @Test("should ignore malformed and unknown entries and keep the rest")
  func ignoresMalformedEntries() {
    let items: [JSONValue] = [
      ["index": 0, "status": "fetched"],
      ["index": -1, "status": "fetched"],
      ["index": 1, "status": "lost"],
      ["index": "2", "status": "fetched"],
      ["index": .double(3.5), "status": "fetched"],
      ["index": 9, "status": "refused"],
      ["index": 10, "status": "refused"],
      "not an object",
      ["index": 0, "status": "corrupt"],
    ]

    let report = FetchStatusBody.decode([
      "message": .string(Self.sentId), "items": .array(JSONArray(items)),
    ])

    // no descriptor has an item past index 9, and the first entry for an index wins
    #expect(
      report == FetchStatusBody(messageId: Self.sentId, statuses: [0: .fetched, 9: .refused]))
  }

  @Test("should drop a body with no usable message id or items")
  func refusesABodyWithoutMessageOrItems() {
    #expect(FetchStatusBody.decode(["message": "has space", "items": []]) == nil)
    #expect(FetchStatusBody.decode(["items": []]) == nil)
    #expect(FetchStatusBody.decode(["message": .string(Self.sentId)]) == nil)
    #expect(FetchStatusBody.decode("text") == nil)
  }

  @Test("reads the fixture")
  func readsTheFixture() throws {
    #expect(
      FetchStatusBody.decode(.object(try fixtureObject("body_fetch_status.json")))
        == FetchStatusBody(
          messageId: Self.sentId, statuses: [0: .fetched, 1: .refused, 2: .expired, 3: .corrupt])
    )
  }

  @Test("names the DIDComm types of the receipts and of the attachment messages")
  func namesTheTypes() {
    #expect(DIDCommType.delivered.rawValue == "https://didcomm.org/navia/1.0/delivered")
    #expect(DIDCommType.fetchStatus.rawValue == "https://didcomm.org/navia-media/1.0/fetch-status")
    #expect(DIDCommType.attachment.rawValue == "https://didcomm.org/navia-media/1.0/attachment")
    #expect(DIDCommType.basicMessage.rawValue == "https://example.org/protocols/basic/1.0/message")
    #expect(DIDCommType.groupInvite.rawValue == "https://didcomm.org/navia/1.0/group-invite")
    #expect(
      DIDCommType.groupInviteAccept.rawValue == "https://didcomm.org/navia/1.0/group-invite-accept")
    #expect(DIDCommType.groupMembers.rawValue == "https://didcomm.org/navia/1.0/group-members")
    #expect(DIDCommType.groupLeave.rawValue == "https://didcomm.org/navia/1.0/group-leave")
    #expect(DIDCommType.groupRemove.rawValue == "https://didcomm.org/navia/1.0/group-remove")
    #expect(Set(DIDCommType.allCases.map(\.rawValue)).count == DIDCommType.allCases.count)
  }

  private func fetchStatus(items: [(index: Int64, status: String)]) -> JSONValue {
    let entries: [JSONValue] = items.map {
      ["index": .integer($0.index), "status": .string($0.status)]
    }
    return ["message": .string(Self.sentId), "items": .array(JSONArray(entries))]
  }
}
