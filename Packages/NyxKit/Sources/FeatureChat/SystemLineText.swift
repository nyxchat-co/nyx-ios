import Foundation
import NyxDesignSystem
import NyxL10n
import NyxProtocol

/// The words of a `SystemLine`, in the device's language. The stored line is a code, so a chat
/// read on a phone set to another language reads in that one.
enum SystemLineText {
  /// The sentence for `line`.
  ///
  /// - Parameters:
  ///   - byName: the name of the member who made the change, or nil when it is unknown or the
  ///     change was learned from a message.
  ///   - byOwn: whether the change came from us, which the sentence says as "you".
  ///   - memberName: the name of the member a member line is about.
  static func of(
    _ line: SystemLine, byName: String?, byOwn: Bool, memberName: String? = nil,
    locale: Locale = L10n.locale
  ) -> String {
    switch line {
    case .timerChanged(let secs, _):
      timerChanged(secs: secs, byName: byName, byOwn: byOwn, locale: locale)
    case .memberChanged(let event, _, _):
      memberChanged(event, memberName: memberName ?? "", byName: byName, byOwn: byOwn)
    case .pinned:
      byOwn
        ? L10n.string(.pinLineYou)
        : L10n.string(.pinLineOther, byName ?? L10n.string(.chatUnknownUser))
    case .unpinned:
      byOwn
        ? L10n.string(.unpinLineYou)
        : L10n.string(.unpinLineOther, byName ?? L10n.string(.chatUnknownUser))
    case .nameChanged(_, let was, let now):
      L10n.string(.profileNameChangedLine, isolated(was), isolated(now))
    case .groupRenamed(_, let now):
      byOwn
        ? L10n.string(.groupRenamedYou, isolated(now))
        : L10n.string(
          .groupRenamedOther, isolated(byName ?? L10n.string(.chatUnknownUser)), isolated(now))
    case .deviceRestored:
      L10n.string(.systemLineDeviceRestored, isolated(byName ?? L10n.string(.chatUnknownUser)))
    case .groupPictureChanged:
      byOwn
        ? L10n.string(.groupPictureChangedYou)
        : L10n.string(
          .groupPictureChangedOther, isolated(byName ?? L10n.string(.chatUnknownUser)))
    }
  }

  /// A name a peer chose, kept from reordering the words around it.
  private static func isolated(_ name: String) -> String { "\u{2068}\(name)\u{2069}" }

  private static func memberChanged(
    _ event: MemberEvent, memberName: String, byName: String?, byOwn: Bool
  ) -> String {
    switch event {
    case .joined: L10n.string(.groupMemberJoined, memberName)
    case .left: L10n.string(.groupMemberLeft, memberName)
    case .admin:
      byOwn ? L10n.string(.groupMemberAdminYou) : L10n.string(.groupMemberAdmin, memberName)
    case .removed:
      byOwn
        ? L10n.string(.groupMemberRemovedYou, memberName)
        : L10n.string(.groupMemberRemovedOther, byName ?? "", memberName)
    }
  }

  private static func timerChanged(
    secs: Int, byName: String?, byOwn: Bool, locale: Locale
  ) -> String {
    if secs == 0 {
      if byOwn { return L10n.string(.chatTimerOffYou) }
      if let byName { return L10n.string(.chatTimerOffOther, byName) }
      return L10n.string(.chatTimerOffUnknown)
    }
    let length = ChatTimerSheet.duration(secs, locale: locale)
    if byOwn { return L10n.string(.chatTimerSetYou, length) }
    if let byName { return L10n.string(.chatTimerSetOther, byName, length) }
    return L10n.string(.chatTimerSetUnknown, length)
  }
}
