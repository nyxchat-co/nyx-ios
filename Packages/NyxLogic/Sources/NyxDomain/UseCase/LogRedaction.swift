import NyxProtocol

/// How the inbound handlers and use cases cut an identifier before it reaches a log: the
/// `redact` of nyx-android's `IncomingChatMessageHandler`, `IncomingDeliveredReceiptHandler`,
/// `IncomingGroupMessageHandler`, `ProcessIncomingInvitationUseCase` and
/// `ProcessInviteAcceptUseCase`, which each hold the same copy.
enum LogRedaction {
  /// Identifiers are cut to this many UTF-16 code units before they reach a log.
  static let prefixLength = 12

  /// `value` cut so that a DID or a nonce never lands in a log whole: `(none)` when it is nil or
  /// empty, `***` when it is no longer than `prefixLength`, and otherwise its first
  /// `prefixLength` UTF-16 code units and `…`.
  static func redact(_ value: String?) -> String {
    guard let value, !value.isEmpty else { return "(none)" }
    if value.kotlinLength <= prefixLength { return "***" }
    return AndroidText.prefix(value, utf16Units: prefixLength) + "…"
  }
}
