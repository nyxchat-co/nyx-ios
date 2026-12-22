import NyxProtocol
import Testing

/// `InboundBodySize`: the field the inbound pipeline writes into the handler document, read as
/// Android reads it. Android has no test class of `InboundBodySize` of its own; these are the
/// cases of `InboundMessageJsonTest` and the attachment and features handler tests, with the
/// 32-bit bound the Kotlin `Int` sets. The domain reads it from here, as nyx-android's handlers
/// read its one `domain/model` copy.
struct InboundBodySizeTests {
  private func document(_ value: JSONValue?) -> JSONObject {
    var message = JSONObject(["type": .string("https://didcomm.org/navia/1.0/features")])
    message[InboundBodySize.fieldBodyBytes] = value
    return message
  }

  @Test("should name the field the inbound pipeline writes")
  func fieldName() {
    #expect(InboundBodySize.fieldBodyBytes == "body_bytes")
  }

  @Test("should read a body size only when it is a JSON integer of at least zero")
  func integerOfAtLeastZero() {
    #expect(InboundBodySize.of(document(.integer(12))) == 12)
    #expect(InboundBodySize.of(document(.string("12"))) == nil)
    #expect(InboundBodySize.of(document(.double(12.0))) == nil)
    #expect(InboundBodySize.of(document(.integer(-1))) == nil)
    #expect(InboundBodySize.of(JSONObject()) == nil)
  }

  @Test("should read the sizes the handlers are given")
  func handlerSizes() {
    #expect(InboundBodySize.of(document(.integer(1_234))) == 1_234)
    #expect(InboundBodySize.of(document(.integer(60_001))) == 60_001)
    #expect(InboundBodySize.of(document(nil)) == nil)
  }

  @Test("should read 0 to Int.MAX_VALUE and nothing past it, as a Kotlin Int or Long holds it")
  func int32Bounds() {
    #expect(InboundBodySize.of(document(.integer(0))) == 0)
    #expect(InboundBodySize.of(document(.integer(2_147_483_647))) == 2_147_483_647)
    #expect(InboundBodySize.of(document(.integer(2_147_483_648))) == nil)
    #expect(InboundBodySize.of(document(.integer(Int64.max))) == nil)
    #expect(InboundBodySize.of(document(.integer(Int64.min))) == nil)
  }

  @Test("should read no size from a boolean, a null, an array or an object")
  func otherValues() {
    #expect(InboundBodySize.of(document(.bool(true))) == nil)
    #expect(InboundBodySize.of(document(.null)) == nil)
    #expect(InboundBodySize.of(document(.array([.integer(12)]))) == nil)
    #expect(InboundBodySize.of(document(.object(JSONObject(["value": .integer(12)])))) == nil)
  }
}
