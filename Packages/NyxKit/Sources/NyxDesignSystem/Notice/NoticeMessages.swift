import NyxL10n

extension NoticeTone {
  /// The tone of a message known only by its string name: a failure reads as an error, a finished
  /// action as a success and anything else as plain information. The Android notifier reads
  /// the names the same way.
  public init(messageKey key: L10nKey) {
    let name = key.rawValue
    if Self.errorWords.contains { name.contains($0) } {
      self = .error
    } else if Self.successWords.contains { name.contains($0) } {
      self = .success
    } else {
      self = .info
    }
  }

  private static let errorWords = [
    "error", "failed", "unopenable", "no_app", "not_available", "cannot", "invalid", "not_accepted",
    "too_",
  ]
  private static let successWords = [
    "copied", "saved", "_done", "toast", "sent", "accepted", "active", "cleared", "verified",
  ]
}

extension InAppNotifier {
  /// Shows the string `key` names, in the tone its name suggests.
  public func show(_ key: L10nKey) {
    show(NoticeTone(messageKey: key), L10n.string(key))
  }

  /// Shows the string `key` names in `tone`.
  public func show(_ tone: NoticeTone, _ key: L10nKey) {
    show(tone, L10n.string(key))
  }
}
