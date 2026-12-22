import NyxDesignSystem
import NyxTestSupport
import SwiftUI
import Testing

@testable import FeatureWhistles

/// The block on the keyboards of other apps, held by the fields a source types into before and
/// while a whistle is started: the first message, and the search of the organisation directory.
/// Each holds it while it is on screen and gives it back when it leaves.
@MainActor
@Suite
struct WhistleKeyboardBlockTests {
  @Test("the first message of a whistle blocks the keyboards of other apps while it is on screen")
  func firstMessageBlocks() {
    let policy = ThirdPartyKeyboardPolicy()
    let host = WindowHost(
      MessageField(
        message: "", texts: StartWhistleTexts(StartWhistleUiState()), onMessageChange: { _ in }
      )
      .nyxTheme()
      .environment(\.thirdPartyKeyboardPolicy, policy))

    host.show()
    #expect(policy.blocksKeyboards)

    host.hide()
    #expect(!policy.blocksKeyboards)
  }

  @Test("the search of the organisation directory blocks them while it is on screen")
  func directorySearchBlocks() {
    let policy = ThirdPartyKeyboardPolicy()
    let host = WindowHost(
      DirectorySearchField(query: "", onQueryChange: { _ in })
        .nyxTheme()
        .environment(\.thirdPartyKeyboardPolicy, policy))

    host.show()
    #expect(policy.blocksKeyboards)

    host.hide()
    #expect(!policy.blocksKeyboards)
  }
}
