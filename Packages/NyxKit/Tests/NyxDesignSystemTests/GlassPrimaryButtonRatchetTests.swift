import Foundation
import Testing

/// Every confirm sheet and dialog takes its buttons from `ModalButtons`: the primary action in a
/// `GlassButton`, with the glass ring, and under it a text-only cancel. A plain `MaterialButton`
/// or a hand-made capsule has no ring, and a `FlatButton` is no cancel of a modal.
struct GlassPrimaryButtonRatchetTests {
  private static let sources = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Sources")

  private static func text(_ path: String) throws -> String {
    try String(contentsOf: sources.appendingPathComponent(path), encoding: .utf8)
  }

  @Test(
    "confirm sheets and dialogs take their buttons from ModalButtons",
    arguments: [
      "NyxDesignSystem/Components/DeleteConfirmationModal.swift",
      "NyxDesignSystem/Components/InfoModal.swift",
      "NyxDesignSystem/Components/CloseWhistleConfirmationModal.swift",
      "NyxDesignSystem/Components/CreateGroupModal.swift",
      "NyxDesignSystem/Components/Support/InvitationSheet.swift",
      "NyxDesignSystem/Selection/SecretCodeSheet.swift",
      "FeatureSettings/Storage/StorageComponents.swift",
      "FeatureChat/Components/LinkConfirmModal.swift",
      "FeatureChat/Components/GroupConfirmationModal.swift",
      "FeatureChat/ContactInfo/VerifyLinkSheet.swift",
      "FeatureChat/Schedule/ScheduleTimeSheet.swift",
      "FeatureContacts/QrScan/CodeEntrySheet.swift",
      "NyxAppCore/Modal/InviteConnectionModal.swift",
    ])
  func confirmsWithModalButtons(path: String) throws {
    let text = try Self.text(path)
    #expect(text.contains("ModalButtons("))
    #expect(!text.contains("MaterialButton("))
    #expect(!text.contains("FlatButton("))
  }

  @Test("ModalButtons confirms with a GlassButton and cancels with a text button")
  func modalButtonsStyle() throws {
    let text = try Self.text("NyxDesignSystem/Components/ModalButtons.swift")
    #expect(text.contains("GlassButton("))
    #expect(text.contains("TextButton("))
    #expect(!text.contains("FlatButton("))
  }
}
