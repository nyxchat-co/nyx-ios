import NyxDomain

/// Where the screen of a call is, one-to-one or group.
enum CallVisibility: Equatable {
  case hidden
  /// An incoming ring that has not shown, as Nyx was off screen.
  case ringUnseen
  case shown
  /// The ended call, on screen until its delay is over.
  case endedShown
  /// The screen is over, and this chat of a call the person came to from outside Nyx opens.
  case returning(String)

  var isShown: Bool { self == .shown || self == .endedShown }
}

/// Whether the person came to a call from outside Nyx, closed, locked or behind another app, and so
/// which chat the end of its screen leads to. Both call screens keep one: a one-to-one call shows it
/// in its states, a group call in what its answer recorded.
struct CameFromOutside {
  /// This call or one that went over into it was answered from outside.
  private var came = false
  /// The chat of the last call that connected since.
  private var chat: String?

  /// The next state of a one-to-one call; `isUnseen` when Nyx was not on screen for it.
  mutating func follow(_ next: CallState, after before: CallPhase, isUnseen: Bool) {
    if [.idle, .ended].contains(before), next.isNonTerminal {
      came = false
      chat = nil
    }
    let rings: [CallPhase] = [.idle, .pendingUnlock, .ringing]
    let isTaken = rings.contains(before) && !rings.contains(next.phase)
    if next.direction == .incoming, next.phase == .unlocking || (isTaken && isUnseen) {
      came = true
    }
    if next.phase == .active, came { chat = next.peer?.conversationID }
  }

  /// A group call of `groupId` that connected was joined from a ring answered from outside.
  mutating func joined(_ groupId: String) { chat = groupId }

  /// The screen is over. The chat opens only while Nyx `isReachable`, in front or locked, and is
  /// not kept for later.
  mutating func screenOver(isReachable: Bool) -> CallVisibility {
    defer { chat = nil }
    guard let chat, isReachable else { return .hidden }
    return .returning(chat)
  }
}
