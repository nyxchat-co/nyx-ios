import NyxFoundation
import NyxPersistence

/// Drops the pair secrets that a main device before 1.0.2 put in the link snapshot: a linked
/// device has no use for them.
public struct LinkedPairSecrets: Sendable {
  private let directory: DeviceDirectory
  private let conversations: ConversationStore

  public init(directory: DeviceDirectory, conversations: ConversationStore) {
    self.directory = directory
    self.conversations = conversations
  }

  /// Tried again when the next session opens, should it fail.
  public func forget() async {
    do {
      if try await !directory.isMain() { try await conversations.clearPairSecrets() }
    } catch {
      NyxLog(.contacts).warning("Pair secrets of a linked device not dropped")
    }
  }
}
