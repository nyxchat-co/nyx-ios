import NyxCall
import NyxData
import NyxProtocol

/// A call turned down or joined on one of the account's devices, told to the others so that they
/// stop ringing (`CallHandledBody`).
extension AppContainer {
  /// What says whether such a word may leave: the level, read fresh, and the DIDs the call is on.
  var callWordGate: CallWordGate {
    CallWordGate(
      usesTor: { [unowned self] in mediatorRouteRepository.isTorForAll },
      isStandardSettled: { [unowned self] in
        mediatorRouteStore.knownDirect && !setPrivacyLevel.isSwitching
      },
      isMailbox: { [unowned self] in await isCallOnMailbox(root: $0) })
  }

  /// Whether `did` of ours is a mailbox. A registry that cannot tell counts it as one.
  func isOnMailbox(_ did: String) async -> Bool {
    if (try? await session().mailboxStore.get(did: did)) != nil { return true }
    return (try? await naviaManager.isMailboxDidIfOpen(did)) ?? true
  }

  /// Whether a call on the chat where we are `root` is on a mailbox: that DID, or the one this
  /// device itself uses under it. A device that cannot tell its own counts as on one.
  func isCallOnMailbox(root: String) async -> Bool {
    let seats = DeviceGroupCallSeats(
      directory: session().deviceDirectory, store: session().deviceStore)
    guard let seat = await seats.ours(root: root) else { return true }
    if await isOnMailbox(root) { return true }
    if seat.utf8.elementsEqual(root.utf8) { return false }
    return await isOnMailbox(seat)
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
    if let groupId = word.groupId {
      await groupRings.handledElsewhere(word.callId, groupId: groupId, word.how)
    } else if word.how == .declined {
      await callController.handle(
        .declinedElsewhere(callID: word.callId, conversationID: conversationId))
    }
  }
}
