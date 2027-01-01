import NyxDomain
import NyxL10n

/// The texts of the Tor screen, which the screen and its tests share.
enum TorSettingsCopy {
  /// The status line: what Tor is doing and through what, in a few words.
  static func status(_ state: TorState, route: TorRouteState) -> String {
    switch (state, route.via) {
    case (.off, _): L10n.string(.torStatusOff)
    case (.connecting(let percent), .direct): L10n.string(.torStatusConnecting, percent)
    case (.connecting(let percent), .snowflake):
      L10n.string(.torStatusConnectingSnowflake, percent)
    case (.connecting(let percent), .webtunnel):
      L10n.string(.torStatusConnectingWebtunnel, percent)
    case (.connected, .direct): L10n.string(.torStatusConnected)
    case (.connected, .snowflake): L10n.string(.torStatusConnectedSnowflakeAuto)
    case (.connected, .webtunnel): L10n.string(.torStatusConnectedWebtunnelAuto)
    case (.failed, _): L10n.string(.torStatusFailed)
    }
  }

  /// Why Tor is not connected, in words a person can act on: the first that applies. `hasLines` is
  /// whether saved webtunnel lines take Snowflake's place.
  static func reason(_ failure: TorFailure, route: TorRouteState, hasLines: Bool) -> String {
    if route.offline { return L10n.string(.torFailureOffline) }
    switch failure {
    case .clockSkewed: return L10n.string(.torFailureClock)
    case .unavailable: return L10n.string(.torFailureUnavailable)
    case .bridge: return L10n.string(.torFailureBridge)
    case .offline, .blocked, .other: break
    }
    if route.unreachable {
      return L10n.string(
        hasLines ? .torFailureUnreachableWebtunnel : .torFailureUnreachableSnowflake)
    }
    switch failure {
    case .blocked where route.via == .direct: return L10n.string(.torFailureBlocked)
    case .offline: return L10n.string(.torFailureOffline)
    default: return L10n.string(.torFailureOther)
    }
  }

  /// The name of a privacy level.
  static func label(_ level: PrivacyLevel) -> String {
    switch level {
    case .standard: L10n.string(.privacyLevelStandard)
    case .tor: L10n.string(.privacyLevelTor)
    case .maximum: L10n.string(.privacyLevelMaximum)
    }
  }

  /// What a privacy level gains and what it gives up, in one line.
  static func description(_ level: PrivacyLevel) -> String {
    switch level {
    case .standard: L10n.string(.privacyLevelStandardDescription)
    case .tor: L10n.string(.privacyLevelTorDescription)
    case .maximum: L10n.string(.privacyLevelMaximumDescription)
    }
  }

  /// Whether a finished action's sentence is good news, which the screen shows in the plain
  /// colour, and not a failure.
  static func isGood(_ notice: TorSettingsNotice) -> Bool {
    notice == .linesSaved || notice == .linesRemoved || notice == .reset
  }

  /// The lines of the sheet that asks before maximum is entered or left.
  static func anonymityLines(entering: Bool, asksByChat: Bool = false) -> [L10nKey] {
    entering
      ? [
        .maxAnonSheetDelay, .maxAnonSheetCalls, .maxAnonSheetBattery,
        // A linked device moves no chats, and loses the ones the main device moves until they are
        // asked for
        asksByChat ? .maxAnonymityCostExistingLinked : .maxAnonSheetMoving,
        .maxAnonSheetTiming,
      ]
      : [.maxAnonOffNote]
  }

  /// What the sheet of a raise says of what was linked below maximum, above everything else; nil
  /// when nothing was.
  static func relink(_ need: RelinkNeed) -> String? {
    if !need.devices.isEmpty {
      return L10n.string(
        .maxAnonymityRelinkDevices, need.devices.map(\.name).joined(separator: ", "))
    }
    return need.thisDevice ? L10n.string(.maxAnonymityRelinkThis) : nil
  }

  /// The count of the move of the chats, onto mailboxes or back to the main account.
  static func progress(_ move: MailboxMigrationProgress) -> String {
    L10n.string(
      move.back ? .maxAnonymityProgressBack : .maxAnonymityProgress, move.moved, move.total)
  }

  /// Why the rest of the chats has not moved yet: a contact who has not answered, or the moves
  /// still to come. The chats that are tried on without an answer get a line that says nothing of
  /// their contacts.
  static func progressNote(_ move: MailboxMigrationProgress) -> String {
    if move.waiting > 0 { return L10n.string(.maxAnonymityProgressWaiting) }
    if move.onlyQuiet { return L10n.string(.maxAnonymityProgressQuiet) }
    return L10n.string(move.back ? .maxAnonymityProgressBackNext : .maxAnonymityProgressNext)
  }

  /// The sentence a finished action ends with.
  static func text(_ notice: TorSettingsNotice) -> String {
    switch notice {
    case .linesSaved: L10n.string(.torNoticeApplied)
    case .linesRemoved: L10n.string(.torNoticeLinesRemoved)
    case .reset: L10n.string(.torNoticeReset)
    case .failed: L10n.string(.torNoticeFailed)
    case .routeNotChanged: L10n.string(.torForAllNotChanged)
    case .routeNotSaved: L10n.string(.torForAllNotSaved)
    }
  }
}
