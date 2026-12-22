import Testing

@testable import FeatureChat

struct ReportMailTests {
  private func mail(_ subject: String, _ body: String) -> String {
    "mailto:report@nyxchat.co?subject=\(subject)&body=\(body)"
  }

  @Test("the link carries the reason and the text and nothing else")
  func carriesTheReasonAndTheText() {
    let cases: [(ReportReason, String, String)] = [
      (.spam, "", mail("Report%3A%20Spam", "Reason%3A%20Spam")),
      (.illegal, "  \n ", mail("Report%3A%20Illegal%20content", "Reason%3A%20Illegal%20content")),
      (
        .other, "a & b #1\nline 2 \u{1F600}",
        mail(
          "Report%3A%20Something%20else",
          "Reason%3A%20Something%20else%0D%0A%0D%0Aa%20%26%20b%20%231%0D%0Aline%202%20%F0%9F%98%80")
      ),
      (
        .threats, "\u{05E9}\u{05DC}\u{05D5}\u{05DD}",
        mail(
          "Report%3A%20Threats%20or%20harassment",
          "Reason%3A%20Threats%20or%20harassment%0D%0A%0D%0A%D7%A9%D7%9C%D7%95%D7%9D")
      ),
    ]
    for (reason, text, expected) in cases {
      #expect(ReportMail.link(reason: reason, text: text) == expected)
    }
  }

  @Test("the text is cut at the limit")
  func cutsTheText() {
    #expect(
      ReportMail.clamp(String(repeating: "a", count: ReportMail.maxText + 5)).count
        == ReportMail.maxText)
  }
}
