import NyxDesignSystem
import NyxTestSupport
import SwiftUI
import Testing

@testable import FeatureChat

/// The block on the keyboards of other apps, held by the views that take text of a conversation,
/// acted on through a window: it holds while the view is on screen and is given back when it
/// leaves. The composer of a whistle holds it, and so does the search of a thread, which stands
/// where the composer was while the thread is searched. nyx-android flags the composer alone; the
/// two fields of one thread are held to the same rule here.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ComposerKeyboardBlockTests {
  private static func state(whistle: Bool, incognitoKeyboard: Bool = false) -> ChatUiState {
    var state = ChatUiState()
    state.conversation = ChatFixture.testConversation()
    state.conversation?.type = whistle ? .whistle : .direct
    state.incognitoKeyboard = incognitoKeyboard
    return state
  }

  /// A composer over `state`, in a window whose environment carries `policy`.
  private static func composerHost(
    _ state: ChatUiState, policy: ThirdPartyKeyboardPolicy
  ) -> WindowHost {
    WindowHost(ComposerProbe(state: state).environment(\.thirdPartyKeyboardPolicy, policy))
  }

  private struct ComposerProbe: View {
    let state: ChatUiState
    @FocusState private var isFocused: Bool

    var body: some View {
      ChatComposer(
        state: state, isFocused: $isFocused,
        actions: ChatComposerActions(
          onCancelReply: {}, onCancelEdit: {}, onDismissLinkPreview: {}, onAttachClick: {},
          onRemoveAttachment: { _ in }, onSendAsFileChange: { _, _ in }, onViewOnceChange: { _ in },
          onRemoveVoiceNote: {},
          onVoiceDraftPlay: {}, onVoiceDraftSeek: { _ in }, onVoiceSpeedCycle: {},
          onVoicePress: {}, onVoiceRelease: {}, onVoiceCancel: {},
          onVoiceLock: {}, onVoiceSend: {}, onAllowMicrophone: {},
          onImagePaste: { _ in }, onPickMention: { _ in }),
        voiceMeter: VoiceMeter(), microphoneRefusal: nil, onMessageChange: { _ in }, onSend: {},
        onScheduleSend: {}
      )
      .nyxTheme()
    }
  }

  private static func searchHost(
    blocksKeyboards: Bool, policy: ThirdPartyKeyboardPolicy
  ) -> WindowHost {
    WindowHost(
      ChatSearchHeader(
        query: "", blocksKeyboards: blocksKeyboards, onQueryChange: { _ in }, onClose: {}
      )
      .nyxTheme()
      .environment(\.thirdPartyKeyboardPolicy, policy))
  }

  @Test("a whistle's composer blocks the keyboards of other apps while it is on screen")
  func whistleComposerBlocks() {
    let policy = ThirdPartyKeyboardPolicy()
    let host = Self.composerHost(Self.state(whistle: true), policy: policy)

    host.show()
    #expect(policy.blocksKeyboards)

    host.hide()
    #expect(!policy.blocksKeyboards)
  }

  @Test("a chat's composer blocks them only when the incognito switch is on")
  func chatComposerFollowsTheSwitch() {
    let plain = ThirdPartyKeyboardPolicy()
    let plainHost = Self.composerHost(Self.state(whistle: false), policy: plain)
    plainHost.show()
    #expect(!plain.blocksKeyboards)
    plainHost.hide()

    let incognito = ThirdPartyKeyboardPolicy()
    let incognitoHost = Self.composerHost(
      Self.state(whistle: false, incognitoKeyboard: true), policy: incognito)
    incognitoHost.show()
    #expect(incognito.blocksKeyboards)
    incognitoHost.hide()
    #expect(!incognito.blocksKeyboards)
  }

  @Test("a thread that has not loaded blocks, so a whistle's field never shows one")
  func unloadedThreadBlocks() {
    let policy = ThirdPartyKeyboardPolicy()
    let host = Self.composerHost(ChatUiState(), policy: policy)

    host.show()

    #expect(policy.blocksKeyboards)
    host.hide()
  }

  @Test("the search of a whistle thread blocks them while it is on screen")
  func searchBlocks() {
    let policy = ThirdPartyKeyboardPolicy()
    let host = Self.searchHost(blocksKeyboards: true, policy: policy)

    host.show()
    #expect(policy.blocksKeyboards)

    host.hide()
    #expect(!policy.blocksKeyboards)
  }

  @Test("the search of an ordinary chat leaves them be")
  func searchOfAChatDoesNotBlock() {
    let policy = ThirdPartyKeyboardPolicy()
    let host = Self.searchHost(blocksKeyboards: false, policy: policy)

    host.show()

    #expect(!policy.blocksKeyboards)
    host.hide()
  }

  @Test("opening the search takes the block over from the composer, with no gap in between")
  func searchTakesOverFromTheComposer() {
    let policy = ThirdPartyKeyboardPolicy()
    let composer = Self.composerHost(Self.state(whistle: true), policy: policy)
    let search = Self.searchHost(blocksKeyboards: true, policy: policy)

    composer.show()
    search.show()
    composer.hide()
    #expect(policy.blocksKeyboards)

    search.hide()
    #expect(!policy.blocksKeyboards)
  }
}
