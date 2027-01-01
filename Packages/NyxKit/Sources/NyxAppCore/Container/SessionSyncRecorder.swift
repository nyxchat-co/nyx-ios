import NyxData
import NyxDomain

/// A `SyncRecording` for what lives above the session (the privacy level), which reaches the
/// session's outbox when it is first needed: the session's graph is not built before then.
struct SessionSyncRecorder: SyncRecording {
  private let target: @Sendable () -> any SyncRecording

  init(_ target: @escaping @Sendable () -> any SyncRecording) {
    self.target = target
  }

  func sent(conversationId: String, inner: String, sentAt: Int64?) async {
    await target().sent(conversationId: conversationId, inner: inner, sentAt: sentAt)
  }

  func read(conversationId: String, until: Int64, wireIds: [String]) async {
    await target().read(conversationId: conversationId, until: until, wireIds: wireIds)
  }

  func conversationChanged(_ conversationId: String) async {
    await target().conversationChanged(conversationId)
  }

  func conversationChanged(_ conversationId: String, sharingStopped: Bool, unread: Bool?) async {
    await target().conversationChanged(
      conversationId, sharingStopped: sharingStopped, unread: unread)
  }

  func pictureChanged(conversationId: String?) async {
    await target().pictureChanged(conversationId: conversationId)
  }

  func localDelete(conversationId: String, wireIds: [String]) async {
    await target().localDelete(conversationId: conversationId, wireIds: wireIds)
  }

  func chatDeleting(conversationId: String) async {
    await target().chatDeleting(conversationId: conversationId)
  }

  func chatDeleted(conversationId: String) async {
    await target().chatDeleted(conversationId: conversationId)
  }

  func memberRemoved(groupId: String, memberDid: String, heard: HeardAction?) async throws {
    try await target().memberRemoved(groupId: groupId, memberDid: memberDid, heard: heard)
  }

  func groupLeft(groupId: String, erase: Bool, heard: HeardAction?) async throws {
    try await target().groupLeft(groupId: groupId, erase: erase, heard: heard)
  }

  func leaving(groupId: String, erase: Bool, heard: HeardAction?, successor: String?) async {
    await target().leaving(groupId: groupId, erase: erase, heard: heard, successor: successor)
  }

  func queuedLeaves() async throws -> [QueuedLeave] {
    try await target().queuedLeaves()
  }

  func rosterSent(groupId: String, envelope: String) async {
    await target().rosterSent(groupId: groupId, envelope: envelope)
  }

  func flushChat(_ conversationId: String) async {
    await target().flushChat(conversationId)
  }

  func levelPicked() async {
    await target().levelPicked()
  }

  func settingsChanged(name: String?, level: String?) async {
    await target().settingsChanged(name: name, level: level)
  }

  func tellLevel(_ level: String) async {
    await target().tellLevel(level)
  }

  func flush(mailbox did: String, authenticatedAt: Int64) async {
    await target().flush(mailbox: did, authenticatedAt: authenticatedAt)
  }

  func flush() async {
    await target().flush()
  }
}
