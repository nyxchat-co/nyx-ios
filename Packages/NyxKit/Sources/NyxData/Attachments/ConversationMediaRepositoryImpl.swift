import NyxDomain
import NyxPersistence

/// `ConversationMediaRepository` over the store's three queries.
///
/// Each reads one row more than the window asks for: that row tells whether older ones exist,
/// without a count, and is not handed on. A link preview is read from the text the message row
/// keeps and never fetched.
public struct ConversationMediaRepositoryImpl: ConversationMediaRepository {
  private let attachmentStore: AttachmentStore

  public init(attachmentStore: AttachmentStore) {
    self.attachmentStore = attachmentStore
  }

  public func observeMedia(conversationId: String, now: Int64, limit: Int) -> AsyncThrowingStream<
    ConversationMediaPage<ConversationMediaItem>, any Error
  > {
    mapStream(
      attachmentStore.observeMediaItems(conversationId: conversationId, now: now, limit: limit + 1)
    ) { rows in try Self.page(rows, limit: limit, ConversationMediaMapper.toDomainModel) }
  }

  public func observeFiles(conversationId: String, now: Int64, limit: Int) -> AsyncThrowingStream<
    ConversationMediaPage<ConversationMediaItem>, any Error
  > {
    mapStream(
      attachmentStore.observeFileItems(conversationId: conversationId, now: now, limit: limit + 1)
    ) { rows in try Self.page(rows, limit: limit, ConversationMediaMapper.toDomainModel) }
  }

  public func observeLinkMessages(conversationId: String, now: Int64, limit: Int)
    -> AsyncThrowingStream<
      ConversationMediaPage<LinkMessage>, any Error
    >
  {
    mapStream(
      attachmentStore.observeLinkMessages(
        conversationId: conversationId, now: now, limit: limit + 1)
    ) { rows in try Self.page(rows, limit: limit, ConversationMediaMapper.toDomainModel) }
  }

  /// The first `limit` of `rows`, mapped, and whether `rows` held more.
  static func page<Row, Mapped: Sendable & Hashable>(
    _ rows: [Row], limit: Int, _ transform: (Row) throws -> Mapped
  ) rethrows -> ConversationMediaPage<Mapped> {
    ConversationMediaPage(
      items: try rows.prefix(limit).map(transform), hasMore: rows.count > limit)
  }
}
