import NyxL10n
import Testing

@testable import NyxAppCore

/// The Calls tab's log and the invite modal's rules.
@MainActor
struct MainScreensTests {
  @Test("the Calls tab starts with an empty log")
  func callsStartEmpty() {
    #expect(CallsViewModel().rows.isEmpty)
  }

  @Test("the invite needs a name that is not blank, and no invite in flight")
  func canInvite() {
    #expect(InviteConnectionModal.canInvite(contactName: "Mark", isLoading: false))
    #expect(!InviteConnectionModal.canInvite(contactName: " \t", isLoading: false))
    #expect(!InviteConnectionModal.canInvite(contactName: "", isLoading: false))
    #expect(!InviteConnectionModal.canInvite(contactName: "Mark", isLoading: true))
  }

  @Test("the invite's title sets the typed name between a first-strong isolate and its end")
  func titleIsolatesTheName() {
    #expect(InviteConnectionModal.title(for: "Mark").contains("\u{2068}Mark\u{2069}"))
    #expect(
      InviteConnectionModal.title(for: "\u{5D3}\u{5E0}").contains("\u{2068}\u{5D3}\u{5E0}\u{2069}"))
  }

  @Test("the invite's error shows its text, with the attempts when it has them")
  func errorText() {
    #expect(
      InviteConnectionModal.errorText(.inviteErrorContactNameRequired, attempts: nil)
        == L10n.string(.inviteErrorContactNameRequired))
    #expect(
      InviteConnectionModal.errorText(.inviteErrorQrGenerationFailed, attempts: 3)
        == L10n.string(.inviteErrorQrGenerationFailed, 3))
  }

  @Test("the tabs are labelled and drawn as Android's, filled when selected")
  func tabs() {
    #expect(BottomNavItem.chats.titleKey == .navChats)
    #expect(BottomNavItem.whistles.titleKey == .navWhistles)
    #expect(BottomNavItem.calls.titleKey == .navCalls)
    #expect(BottomNavItem.settings.titleKey == .navSettings)
    for item in BottomNavItem.allCases {
      #expect(item.icon(isSelected: true) != item.icon(isSelected: false))
    }
  }
}
