import NyxDomain

/// What the repository tells the other devices of the account (`SyncRecording`).
extension GroupRepositoryImpl {
  public func setSyncRecorder(_ recorder: any SyncRecording) {
    syncRecorder.withLock { $0 = recorder }
  }

  var sync: (any SyncRecording)? { syncRecorder.withLock { $0 } }
}
