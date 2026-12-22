import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol

/// What the repository tells the other devices of the account (`SyncRecording`).
extension GroupRepositoryImpl {
  public func setSyncRecorder(_ recorder: any SyncRecording) {
    syncRecorder.withLock { $0 = recorder }
  }

  /// A leave or a removal of ours, which each other device of the account carries out as well.
  func recordGroupAction(groupId: String, type: DIDCommType, body: JSONObject) async {
    guard let recorder = syncRecorder.withLock({ $0 }), let text = body.serialized() else { return }
    let inner = SyncInner.inner(
      id: WireLimits.newID(), type: type.rawValue, body: text, createdTime: clock.currentTimeMillis)
    guard let json = inner.serialized() else { return }
    await recorder.sent(conversationId: groupId, inner: json)
  }
}
