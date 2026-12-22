/// The `navia-whistle/1.0/erase` frame: a source asks the organisation to erase the thread it
/// holds with it. It goes from the source's whistle DID to the organisation's opener DID, bare, with
/// the body `{}`.
public enum WhistleEraseCodec {
  /// The plaintext of the erase: `id`, `type`, `from`, `to` (the opener DID alone) and the body
  /// `{}`, in that order, without whitespace. The same document as the gateway's fixture
  /// (`docs/fixtures/whistle-erase.json`); this writer escapes `/` as org.json does, which that file
  /// does not.
  public static func envelope(id: String, whistleDid: String, openerDid: String) -> String {
    ControlEnvelope.frame(
      .whistleErase, body: JSONObject(), from: whistleDid, to: openerDid, id: id)
  }
}
