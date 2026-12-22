public import NyxProtocol

/// What a whistle thread's attachments go by (`docs/protocols/attachments.md`), per thread: what
/// its organisation takes from the source, and whether the source has sent an image there yet.
///
/// What the organisation takes is one record per thread, `whistle_features`: whether it lists
/// `attachments/1`, its `receive` kinds and its `max_bytes`. The accept fills it
/// (`storeFromAccept`); it goes with its conversation. Reads give it as a `PeerAttachmentSupport`:
/// `unknown` while nothing is stored (a thread still pending),
/// `unsupported` when the organisation lists no `attachments/1`, and `supported` with its kinds
/// and size otherwise.
public protocol WhistleAttachmentsRepository: Sendable {
  /// What `conversationId`'s organisation takes, now and on every change.
  ///
  /// Cold: each stream reads the store when it is iterated and yields again on every change,
  /// until the caller stops iterating.
  func observeSupport(conversationId: String) -> AsyncThrowingStream<
    PeerAttachmentSupport, any Error
  >

  /// What `conversationId`'s organisation takes now.
  func support(conversationId: String) async throws -> PeerAttachmentSupport

  /// Records what the accept that bound `conversationId`'s thread DID says: its `features` and
  /// `attachments` members, read by the rules of a features body. An accept that lists no
  /// `attachments/1`, or whose members break those rules, records that the organisation takes
  /// none. Other members of `acceptBody` are ignored.
  func storeFromAccept(conversationId: String, acceptBody: JSONObject) async throws

  /// Whether this device has sent an image in `conversationId` yet, in any state: the warning of
  /// the attachments protocol comes before the first one.
  func hasSentImage(conversationId: String) async throws -> Bool
}
