import NyxData
import NyxDomain

/// A `SyncRecording` for what lives above the session (the privacy level), which reaches the
/// session's outbox when it is first needed: the session's graph is not built before then.
struct SessionSyncRecorder: SyncRecording {
  private let target: @Sendable () -> any SyncRecording

  init(_ target: @escaping @Sendable () -> any SyncRecording) {
    self.target = target
  }

  func sent(conversationId: String, inner: String) async {
    await target().sent(conversationId: conversationId, inner: inner)
  }

  func read(conversationId: String, until: Int64) async {
    await target().read(conversationId: conversationId, until: until)
  }

  func conversationChanged(_ conversationId: String) async {
    await target().conversationChanged(conversationId)
  }

  func localDelete(conversationId: String, wireIds: [String]) async {
    await target().localDelete(conversationId: conversationId, wireIds: wireIds)
  }

  func chatDeleted(conversationId: String) async {
    await target().chatDeleted(conversationId: conversationId)
  }

  func settingsChanged(name: String?, level: String?) async {
    await target().settingsChanged(name: name, level: level)
  }

  func flush() async {
    await target().flush()
  }
}
