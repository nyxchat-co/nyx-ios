import Foundation
import NyxL10n

/// The reasons a report offers; `subject` is the English name that goes into the mail, whatever
/// the app's language.
enum ReportReason: CaseIterable {
  case spam
  case threats
  case illegal
  case other

  var subject: String {
    switch self {
    case .spam: "Spam"
    case .threats: "Threats or harassment"
    case .illegal: "Illegal content"
    case .other: "Something else"
    }
  }

  var labelKey: L10nKey {
    switch self {
    case .spam: .chatReportReasonSpam
    case .threats: .chatReportReasonThreats
    case .illegal: .chatReportReasonIllegal
    case .other: .chatReportReasonOther
    }
  }
}

/// A report is a mail the person sends from their own address: the app builds the link and hands
/// it to the mail app. Only the reason and what the person wrote go into it, never a name, an
/// identifier or anything from the chat, and nothing is kept.
enum ReportMail {
  static let address = "report@nyxchat.co"
  static let maxText = 1000

  /// `text` cut to `maxText` characters.
  static func clamp(_ text: String) -> String {
    String(text.prefix(maxText))
  }

  static func link(reason: ReportReason, text: String) -> String {
    let written = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let body =
      written.isEmpty ? "Reason: \(reason.subject)" : "Reason: \(reason.subject)\n\n\(written)"
    let lines = body.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(
      of: "\n", with: "\r\n")
    return "mailto:\(address)?subject=\(encode("Report: \(reason.subject)"))&body=\(encode(lines))"
  }

  private static let unreserved = CharacterSet(
    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

  private static func encode(_ value: String) -> String {
    value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
  }
}
