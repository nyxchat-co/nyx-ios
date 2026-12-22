import Foundation
import LiveKit
import Testing

@testable import NyxGroupCall

@Suite struct LiveKitGroupCallMediaTests {
  @Test func theRoomEncryptsMediaOnlyAndNotTheDataChannel() {
    let options = LiveKitGroupCallMedia.roomOptions(
      keyProvider: BaseKeyProvider(options: KeyProviderOptions(sharedKey: false)))

    #expect(options.e2eeOptions != nil)
    #expect(options.encryptionOptions == nil)
  }

  @Test func everyKeyIndexOfALeaverIsOverwrittenSoItsFramesNoLongerOpen() async throws {
    let media = LiveKitGroupCallMedia()
    await media.prepare(callId: "call", pid: "me")
    let provider = try #require(media.keyProvider)
    let key = Data(repeating: 7, count: 32)
    for index in [0, 5, 15] { await media.setKey(key, of: "leaver", at: index) }
    await media.setKey(key, of: "stays", at: 0)
    let leaverBefore = try [0, 5, 15].map {
      try #require(provider.exportKey(participantId: "leaver", index: Int32($0)))
    }
    let staysBefore = try #require(provider.exportKey(participantId: "stays", index: 0))

    await media.dropKeys(of: "leaver")

    for (index, before) in zip([0, 5, 15], leaverBefore) {
      #expect(provider.exportKey(participantId: "leaver", index: Int32(index)) != before)
    }
    #expect(provider.exportKey(participantId: "stays", index: 0) == staysBefore)
  }

  @Test(
    "only a GCM track of a proven pid is received",
    arguments: [
      (EncryptionType.gcm, true, true), (.gcm, false, false), (.none, true, false),
      (.none, false, false), (.custom, true, false),
    ])
  func receives(encryption: EncryptionType, proven: Bool, received: Bool) {
    #expect(LiveKitGroupCallMedia.mayReceive(encryption: encryption, proven: proven) == received)
  }

  @Test(
    "only a missing, wrong or broken key is a failure of the key",
    arguments: [
      (E2EEState.new, false), (.ok, false), (.key_ratcheted, false), (.missing_key, true),
      (.encryption_failed, false), (.decryption_failed, true), (.internal_error, true),
    ])
  func keyFailures(state: E2EEState, failure: Bool) {
    #expect(LiveKitGroupCallMedia.isKeyFailure(state) == failure)
  }
}
