import NyxDesignSystem
import NyxDomain
import Testing

@testable import FeatureChat

/// The blur behind a chat's sheets: nyx-android's `ChatHazeSourcesTest`.
///
/// Android pins that a sheet's blur area sits on a Haze state of its own, because Haze 0.6.2
/// redraws a source only when an area is added, moved or restyled, or when the last area goes: a
/// sheet on the composer's state left its blur on screen after it closed. Nothing here is a Haze
/// state: the screen blurs its content by a flag read from the state, so a blur that outlives its
/// sheet is a flag that stays up. These cases read that flag as the screen does
/// (`ChatScreen.isBlurredBehind`), the sheet opening raising it and its closing taking it away
/// while the composer's glass stays, which is the case's three steps.
@MainActor
struct ChatHazeSourcesTests {
  private let loaded = ChatUiState()

  private func blurred(_ state: ChatUiState, export: AttachmentExportUi = AttachmentExportUi())
    -> Bool
  {
    ChatScreen.isBlurredBehind(state, exportModalVisible: export.isModalVisible)
  }

  @Test(
    "should keep a sheet's blur off the composer's glass, and take it away when the sheet closes")
  func blurFollowsTheSheet() {
    var state = loaded
    #expect(!blurred(state), "no sheet yet")

    state.showChatMenu = true
    #expect(blurred(state), "the sheet's backdrop")

    state.showChatMenu = false
    #expect(!blurred(state), "the sheet's blur is gone")
  }

  @Test("should blur behind every sheet and confirmation of the chat, and no other state")
  func blurBehindEverySheet() {
    let flags: [(String, (inout ChatUiState) -> Void)] = [
      ("attach sheet", { $0.showAttachSheet = true }),
      ("whistle warning", { $0.whistleConfirmations = [WhistleConfirmation(.photo)] }),
      ("members sheet", { $0.showMembersSheet = true }),
      (
        "member removal",
        {
          $0.memberPendingRemoval = GroupMemberUi(
            groupDid: "did:key:zBob", name: "Bob", isSelf: false)
        }
      ),
      ("leave group", { $0.showLeaveGroupConfirmation = true }),
      ("chat menu", { $0.showChatMenu = true }),
      ("close whistle", { $0.showCloseWhistleConfirmation = true }),
      ("delete", { $0.showDeleteConfirmation = true }),
    ]

    for (name, raise) in flags {
      var state = loaded
      raise(&state)
      #expect(state.isAnyModalShowing, "\(name)")
      #expect(blurred(state), "\(name)")
    }
    // The composer's own state and a pending note are no modal
    var composing = loaded
    composing.pendingVoiceNote = PendingVoiceNote(durationMs: 1_000)
    composing.isSearching = true
    #expect(!blurred(composing))
  }

  @Test("should blur behind the export menu and its confirmation, and clear when they close")
  func blurBehindExport() {
    let item = ChatFixture.attachmentUi(.available, isOwn: false, kind: .image)
    var export = AttachmentExportUi(
      menu: ExportMenuUi(item: item, actions: [.share], warning: .none, save: nil))
    #expect(blurred(loaded, export: export))

    export.menu = nil
    #expect(!blurred(loaded, export: export))

    export.preparing = true
    #expect(!blurred(loaded, export: export), "a copy being prepared is no sheet")
  }

  @Test("should blur behind the reactors sheet while it is up")
  func blurBehindReactors() {
    #expect(!ChatScreen.isBlurredBehind(loaded, exportModalVisible: false))
    #expect(ChatScreen.isBlurredBehind(loaded, exportModalVisible: false, reactorsVisible: true))
  }
}
