import NyxCall
import NyxData
import NyxProtocol

/// A call turned down or joined on one of the account's devices, told to the others so that they
/// stop ringing (`CallHandledBody`).
extension AppContainer {
  /// What says whether such a word may leave: the level, read fresh, and the DID the call is on.
  var callWordGate: CallWordGate {
    CallWordGate(
      usesTor: { [unowned self] in mediatorRouteRepository.isTorForAll },
      isMailbox: { [unowned self] in (try? await accountLinks.carries($0)) ?? true })
  }

  /// Tells the other devices of a call on the chat `conversationId`, where we are `ourDid`, which
  /// began `ageMs` ago. A locked app opens nothing for it.
  func tellCallHandled(
    _ word: CallHandledBody, conversationId: String, ourDid: String, ageMs: Int64
  ) async {
    guard !isAppLocked() else { return }
    await session().syncOutbox.callHandled(
      word, conversationId: conversationId, ourDid: ourDid, ageMs: ageMs)
  }

  /// The same for a group call, whose chat is the group.
  func tellCallHandled(_ word: CallHandledBody, groupId: String, ageMs: Int64) async {
    guard !isAppLocked(),
      let ourDid = try? await session().groupMemberStore.getOurGroupDid(groupId: groupId)
    else { return }
    await tellCallHandled(word, conversationId: groupId, ourDid: ourDid, ageMs: ageMs)
  }

  /// Another device of ours told of a call of the chat `conversationId`. A one-to-one call answered
  /// there is told by its caller's `end`, so only a decline is taken for one.
  func callHandledElsewhere(_ word: CallHandledBody, conversationId: String) async {
    if word.groupId != nil {
      await groupRings.handledElsewhere(word.callId, word.how)
    } else if word.how == .declined {
      await callController.handle(
        .declinedElsewhere(callID: word.callId, conversationID: conversationId))
    }
  }
}
