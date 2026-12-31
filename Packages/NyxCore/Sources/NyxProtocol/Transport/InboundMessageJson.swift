import NyxFoundation

/// Builds the JSON document every inbound message handler reads, from the fields of an unpacked
/// DIDComm message: the port of nyx-android's `data/websocket/InboundMessageJson.kt`. Kept pure
/// (plain values in, `JSONObject` out) so the body-decoding rules run in a plain unit test, free of
/// Navia types and a live socket.
///
/// ## Why the body needs decoding
/// The Navia FFI hands the body over as text, and handlers read it with `optString("body")` or
/// `optJSONObject("body")`. Since Navia 1.3.3 a String body arrives as the text itself, so a basic
/// chat message (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet") reaches this
/// type as `Hello`, ready for `optString`. Object and array bodies, which every `navia-whistle`,
/// `navia/1.0` and forward message carries, arrive as their JSON text, so this type parses that
/// text back into a `JSONObject` or a `JSONArray`. A basic chat message body reaches the handlers
/// as the exact text that arrived, and so does every other body that is not one whole object or
/// array.
///
/// ## Why the parse is gated on the message type
/// At the 1.3.3 FFI a String body and an object body are the same thing, text: a chat typed as
/// `{"a":1}` and a receipt whose body is that object arrive identically. org.json is lenient on top
/// of that. It reads `[ok]` as `["ok"]` and `{a:1}` as `{"a":1}`, and writing the value back
/// escapes slashes and drops whitespace, so parsing a chat body would rewrite text org.json reads
/// leniently, such as `[ok]`, `[edited]` or `{a:1}`. (Strict JSON text is already turned into an
/// object by the sender's Navia pack, `conversions.rs`, and arrives compact.) `build` therefore
/// keeps a basic message body exactly as it arrived and parses the body of every other type, each
/// of which carries an object by protocol.
///
/// ## Where the FFI body rule lives
/// navia `rust/navia-core/src/ffi/conversions.rs` (`body_to_ffi_text`) owns it: a string body comes
/// back verbatim, an object or array body as compact JSON text, and a number, bool or null body as
/// its JSON text (`42`, `true`, `null`). A body that merely looks like a JSON string literal, such
/// as `"quoted"` or `"a\nb"`, is the text the sender typed and stays the text that arrived.
///
/// ## Why the document carries no sender proof
/// `from` is plaintext chosen by whoever built the frame, so only the keys that sealed the frame
/// can prove it. Since Navia 2.0.0 `unpack` returns a message only when they did: it requires an
/// authcrypt layer, `from` present and equal to the DID of the key that authcrypted the frame, and
/// `created_time` and `expires_time` set and current. A frame that fails any of that does not unpack
/// and never reaches `build`, so a document's `from` is always the proven sender and no handler
/// checks it again. The document carries no flag a peer could claim for itself, and `build` takes
/// none.
///
/// ## Why the document carries the body's size
/// A body limit holds on the text that arrived, and the parsed body cannot show it: org.json
/// writes a number back in its own form, so a body made long by digits comes back short. `build`
/// therefore measures the FFI body text, before anything parses it, and writes its UTF-8 length
/// under `body_bytes` (`InboundBodySize`) for the handlers that hold a body to a size
/// (`docs/protocols/attachments.md`, "Capabilities: `features`"). The field is the pipeline's to
/// write: only a document `build` made carries it, and a handler that finds none drops the
/// document.
///
/// ## Why the document carries the channel
/// A peer message reaches the handlers either as the inner message of a ratchet frame or bare
/// (`InboundChannel`). The pipeline writes which, and the outer `created_time` of the frame, and
/// nothing a peer sends can name either: the document is built from the unpacked fields.
///
/// ## Why the document carries the mediator's received time
/// A message that waited in the mediator's queue while the device was offline should be stamped
/// with when it was sent, not fetched. The delivery frame's `received_at` (`InboundReceivedAt`) is
/// written under the same name for the handlers that stamp a message. A resend of history also
/// carries the time the message was written (`sent_at`, from the sealed inner message), which the
/// same handlers stamp it with instead.
public enum InboundMessageJson {
  private static let fieldID = "id"
  private static let fieldType = "type"
  private static let fieldFrom = "from"
  private static let fieldTo = "to"
  private static let fieldBody = "body"

  /// The device DID a frame arrived from, when `from` names the root of that device (navia's
  /// `docs/protocol.md`, 2.7): a reply that must reach one device goes to this DID, never to the
  /// root. Absent when the sender used the root itself.
  public static let fieldVia = "via"

  /// The tag of the device list of ours the sender used (`RatchetWire.Inner.dl`), when it named
  /// one.
  public static let fieldDl = "dl"

  /// The time in milliseconds the sender wrote on the sealed inner message
  /// (`RatchetWire.Inner.createdTime`): what a message relayed to our other devices keeps.
  public static let fieldInnerCreated = "inner_created"

  /// Set on a message our main device handed over long after it was sent: it is stored like any
  /// other and notifies nobody. Only the sync applier writes it, into a document it builds itself;
  /// `build` never does, so nothing a peer sends can claim it.
  public static let fieldLate = "sync_late"

  /// What the handlers get in place of a document org.json cannot write back: it names no type, so
  /// no handler claims it.
  public static let emptyDocument = "{}"

  private static let log = NyxLog(.websocket)

  /// The handler-facing message: `id`, `type`, `from` (only when present), `to` as an array,
  /// `body`, which is the text that arrived for a basic chat message and `bodyValue(_:)` of that
  /// text for every other type, and the body text's UTF-8 length. `from` is the sender Navia proved
  /// (see "Why the document carries no sender proof" above).
  public static func build(
    id: String,
    type: String,
    from: String?,
    to: [String],
    body: String,
    receivedAt: Int64? = nil,
    channel: String? = nil,
    createdTime: Int64? = nil,
    sentAt: Int64? = nil,
    via: String? = nil,
    dl: String? = nil,
    innerCreated: Int64? = nil
  ) -> JSONObject {
    let decodedBody = type == DIDCommType.basicMessage.rawValue ? .string(body) : bodyValue(body)
    var document = JSONObject()
    document.put(fieldID, id)
    document.put(fieldType, type)
    if let from { document.put(fieldFrom, from) }
    document.put(fieldTo, JSONArray(to))
    // A string, an object or an array, none of which put refuses
    try? document.put(fieldBody, decodedBody)
    document.put(InboundBodySize.fieldBodyBytes, Int64(body.utf8.count))
    if let receivedAt { document.put(InboundReceivedAt.fieldReceivedAt, receivedAt) }
    if let channel { document.put(InboundChannel.fieldChannel, channel) }
    if let createdTime { document.put(InboundChannel.fieldCreatedTime, createdTime) }
    if let sentAt { document.put(InboundReceivedAt.fieldSentAt, sentAt) }
    if let via { document.put(fieldVia, via) }
    if let dl { document.put(fieldDl, dl) }
    if let innerCreated { document.put(fieldInnerCreated, innerCreated) }
    return document
  }

  /// Decodes the body text into a `JSONObject` or a `JSONArray` when the whole text is one, and
  /// otherwise hands back the text that arrived as a string. `build` calls it for every type
  /// except the basic chat message, whose body stays the text that arrived.
  ///
  /// org.json is lenient: it reads unquoted words, single-quoted strings, `#`, `//` and block
  /// comments and `=`/`;` separators. Parsing is therefore gated on the first non-blank character
  /// being `{` or `[`, and a value only counts when it spans the whole text. Body text such as
  /// `123`, `true`, `hello` or `"quoted"` always stays the text that arrived. An object or array
  /// followed by anything at all, U+0000 or a comment included, keeps the whole body as the text
  /// that arrived.
  public static func bodyValue(_ raw: String) -> JSONValue {
    let text = JavaText.kotlinTrim(raw)
    switch text.utf16.first {
    case 0x7B:  // {
      if case .object(let object) = parseWhole(String(text)) { return .object(object) }
    case 0x5B:  // [
      if case .array(let array) = parseWhole(String(text)) { return .array(array) }
    default:
      break
    }
    return .string(raw)
  }

  /// Exactly one JSON value spanning `text`, or nil.
  ///
  /// `text` arrives trimmed, so the value spans it exactly when the reader has nothing left after
  /// it (`JSONTokener.hasMore` is false). Skipping whitespace after the value cannot answer that:
  /// it skips `#`, `//` and block comments on the way, so `{"a":1}` followed by a comment would
  /// pass for a whole object.
  ///
  /// The reader recurses once per nesting level, so text nested past `JsonText.maxDepth` stays the
  /// text that arrived: nothing deeper than that is a body any handler reads, and Android's
  /// reader would overflow its stack on thousands of levels (`f5a0cfa`).
  private static func parseWhole(_ text: String) -> JSONValue? {
    if JsonText.exceedsDepth(text) { return nil }
    var tokener = JSONTokener(text)
    guard let value = try? tokener.nextValue(), !tokener.hasMore else { return nil }
    return value
  }

  /// The text of a handler document, or `emptyDocument` when org.json cannot write
  /// `document` back: a peer body that carries a number org.json read but cannot print would
  /// otherwise leave nothing the pipeline can hand on.
  public static func render(_ document: JSONObject) -> String {
    guard let text = document.serialized() else {
      // Type only: the body is the peer's text, and a count of one is all the log needs.
      let type = document.optString(fieldType)
      log.warning(
        "Handler document cannot be written back (\(type)); handing on an empty document"
      )
      return emptyDocument
    }
    return text
  }
}

/// The size an inbound message's body had on the wire.
///
/// A body limit has to be measured on the text the Navia FFI hands over (`DIDCommMessage.body`),
/// serde_json's compact form with every number as the sender wrote it, before anything parses it.
/// org.json reads an integer beyond `Long`, and every number with a fraction or an exponent, as a
/// double and writes it back in its own form, so no length measured from the parsed body, or from
/// text rendered from it, can stand in (`docs/protocols/attachments.md`, "On the device"). The
/// inbound pipeline measures that text and writes the UTF-8 byte count into the handler document
/// under `fieldBodyBytes`. Only the document of a message that unpacked carries it: a raw frame
/// that claims it has it removed.
public enum InboundBodySize {
  /// Top-level field of the handler document that carries the body's UTF-8 length on the wire.
  public static let fieldBodyBytes = "body_bytes"

  /// The body size the inbound pipeline wrote into `message`, or nil when it carries none or a
  /// value that is not a JSON integer from 0 to `Int32.max`, the most an Android `Int` holds.
  public static func of(_ message: JSONObject) -> Int? {
    guard case .integer(let value) = message.opt(fieldBodyBytes), (0...Int64(Int32.max)) ~= value
    else { return nil }
    return Int(value)
  }
}
