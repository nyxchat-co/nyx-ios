import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol

/// `WhistleAttachmentsRepository` over the database: `whistle_features`, and the attachment rows
/// for `hasSentImage(conversationId:)`.
///
/// An accept's `features` and `attachments` members are read by `PeerFeaturesCodec`, the rules of
/// the attachments protocol; the record keeps what they say, not their text. The accept's other
/// members are none of the codec's business.
public struct WhistleAttachmentsRepositoryImpl: WhistleAttachmentsRepository {
  /// What separates the kinds of a record's `receive`.
  static let kindSeparator: Unicode.Scalar = ","

  private let whistleFeaturesStore: WhistleFeaturesStore
  private let attachmentStore: AttachmentStore
  private let conversationStore: ConversationStore

  public init(
    whistleFeaturesStore: WhistleFeaturesStore,
    attachmentStore: AttachmentStore,
    conversationStore: ConversationStore
  ) {
    self.whistleFeaturesStore = whistleFeaturesStore
    self.attachmentStore = attachmentStore
    self.conversationStore = conversationStore
  }

  public func observeSupport(conversationId: String) -> AsyncThrowingStream<
    PeerAttachmentSupport, any Error
  > {
    distinctUntilChanged(
      mapStreamAsync(whistleFeaturesStore.observe(conversationId: conversationId)) { row in
        row.map(Self.supportOf) ?? .unknown
      })
  }

  public func support(conversationId: String) async throws -> PeerAttachmentSupport {
    try await whistleFeaturesStore.get(conversationId: conversationId).map(Self.supportOf)
      ?? .unknown
  }

  public func storeFromAccept(conversationId: String, acceptBody: JSONObject) async throws {
    let features: PeerFeatures
    if case .valid(let parsed) = PeerFeaturesCodec.parse(acceptBody) {
      features = parsed
    } else {
      features = PeerFeatures(features: [String]())
    }
    try await whistleFeaturesStore.upsert(Self.rowOf(conversationId, features))
  }

  public func hasSentImage(conversationId: String) async throws -> Bool {
    guard let row = try await conversationStore.getConversationById(conversationId) else {
      return false
    }
    let conversation = ConversationMapper.toDomainModel(row)
    guard let ourDid = conversation.participants.first(where: \.isCurrentUser)?.userId,
      !KotlinText.isBlank(ourDid)
    else { return false }
    return try await attachmentStore.hasItemOfKindFrom(
      conversationId: conversationId, senderDid: ourDid, kind: AttachmentKind.image.rawValue)
  }

  /// The record of what `features` says for `conversationId`: whether it lists `attachments/1`,
  /// and its `receive` kinds, by their Kotlin names in the order of `AttachmentKind`, and its
  /// `max_bytes`, 0 when it lists none.
  private static func rowOf(_ conversationId: String, _ features: PeerFeatures)
    -> WhistleFeaturesRecord
  {
    let attachments = features.attachments
    return WhistleFeaturesRecord(
      conversationId: conversationId,
      supportsAttachments: attachments != nil,
      receive: (attachments?.receive ?? []).sorted().map(\.rawValue)
        .joined(separator: String(kindSeparator)),
      maxBytes: attachments?.maxBytes ?? 0)
  }

  /// What `row` says about sending the organisation an attachment; a kind name this build does
  /// not know is skipped.
  private static func supportOf(_ row: WhistleFeaturesRecord) -> PeerAttachmentSupport {
    guard row.supportsAttachments else { return .unsupported }
    let names = row.receive.unicodeScalars
      .split(separator: kindSeparator, omittingEmptySubsequences: false)
      .map { String(String.UnicodeScalarView($0)) }
    let receive = names.compactMap { name in
      AttachmentKind.allCases.first { KotlinText.equals($0.rawValue, name) }
    }
    return .supported(receive: Set(receive), maxBytes: row.maxBytes)
  }
}
