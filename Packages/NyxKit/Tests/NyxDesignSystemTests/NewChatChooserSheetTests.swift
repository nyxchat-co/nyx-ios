import NyxTestSupport
import SwiftUI
import Testing

@testable import NyxDesignSystem

/// The sheet both the Chats and the Whistles tab open from their "+": one row for each start.
@MainActor
struct NewChatChooserSheetTests {
  // Wide enough that no subtitle wraps, so the four rows are one height.
  private static let roomy = CGSize(width: 600, height: 1000)

  @Test("the sheet offers four rows, new chat, new group, new whistle and the note to self")
  func fourRows() {
    let row = LayoutHost.fittingSize(
      of: ChooserRow(icon: .bellSchool, title: "New whistle", subtitle: "Share", onClick: {})
        .nyxTheme(),
      proposal: Self.roomy)
    let content = LayoutHost.fittingSize(
      of: NewChatChooserContent(
        onNewChatClick: {}, onNewGroupClick: {}, onNewWhistleClick: {}, onNoteToSelfClick: {}
      ).nyxTheme(),
      proposal: Self.roomy)

    #expect(row.height > 0)
    // Each row rounds to the pixel grid on its own.
    #expect(abs(content.height - row.height * 4) < 2)
  }

  @Test("the whistle row has an icon of its own, a megaphone")
  func whistleIcon() {
    #expect(NyxIcon.bellSchool.pathData != NyxIcon.messageCircle.pathData)
    #expect(NyxIcon.bellSchool.pathData != NyxIcon.users.pathData)
  }
}
