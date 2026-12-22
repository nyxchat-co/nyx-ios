import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxTestSupport
import SwiftUI
import Testing
import ViewInspector

@testable import FeatureChats

/// The views of a list in selection mode, read through their view trees: the top bar with its
/// count, the action bar, the row the secret code shows, and the form that sets the code. The
/// selection they act on is `ConversationSelectionTests`' (NyxDesignSystem).
@MainActor
@Suite
struct SelectionViewsTests {
  private let taps = Recorder<String>()

  // MARK: Top bar

  @Test("the top bar says how many rows are selected, and Exit and Select all do their part")
  func topBar() throws {
    let bar = SelectionTopBar(
      count: 3, onExit: { taps.append("exit") }, onSelectAll: { taps.append("all") })
    let tree = try bar.inspect()

    _ = try tree.find(text: L10n.string(.selectionCount, 3))
    let buttons = try tree.findAll(ViewType.Button.self)
    #expect(buttons.count == 2)
    for button in buttons { try button.tap() }

    #expect(Set(taps.values) == ["exit", "all"])
    #expect(taps.values.count == 2)
  }

  // MARK: Action bar

  @Test("the action bar draws one button for each action, in order, each handing its action back")
  func actionBar() throws {
    let handed = Recorder<ConversationAction>()
    let actions: [ConversationAction] = [.pin, .mute, .markRead, .hide, .delete]
    let bar = ConversationActionBar(actions: actions, onAction: { handed.append($0) })
    let tree = try bar.inspect()

    for action in actions {
      try tree.find(button: L10n.string(action.labelKey)).tap()
    }

    #expect(handed.values == actions)
  }

  @Test("the action bar draws no button for an action it is not given")
  func actionBarOmits() throws {
    let bar = ConversationActionBar(actions: [.mute], onAction: { _ in })
    let tree = try bar.inspect()

    #expect(throws: (any Error).self) { try tree.find(button: L10n.string(.chatMenuActionDelete)) }
    _ = try tree.find(button: L10n.string(.chatMenuActionMute))
  }

  // MARK: Hidden chats row

  @Test("the hidden chats' row says so and opens the list when tapped")
  func hiddenRow() throws {
    let row = HiddenChatsRow(onClick: { taps.append("open") })

    try row.inspect().find(button: L10n.string(.hiddenChatsRow)).tap()

    #expect(taps.values == ["open"])
  }

  // MARK: The code form

  private func form(
    error: SecretCodeError? = nil, isSaving: Bool = false, cancellable: Bool = false
  ) -> SecretCodeForm {
    SecretCodeForm(
      error: error, isSaving: isSaving,
      onSubmit: { code, repeated in taps.append("\(code)/\(repeated)") },
      onCancel: cancellable ? { taps.append("cancel") } : nil)
  }

  @Test("the form shows its title, its explainer and no error by default")
  func formText() throws {
    let tree = try form().inspect()

    _ = try tree.find(text: L10n.string(.secretCodeTitle))
    _ = try tree.find(text: L10n.string(.secretCodeExplainer))
    for error in SecretCodeError.allCases {
      #expect(throws: (any Error).self) { try tree.find(text: L10n.string(error.messageKey)) }
    }
  }

  @Test("the form shows the message of each error")
  func formErrors() throws {
    for error in SecretCodeError.allCases {
      let tree = try form(error: error).inspect()

      _ = try tree.find(text: L10n.string(error.messageKey))
    }
  }

  @Test("every error has its own message")
  func errorMessagesDiffer() {
    let texts = SecretCodeError.allCases.map { L10n.string($0.messageKey) }

    #expect(Set(texts).count == SecretCodeError.allCases.count)
  }

  @Test("Cancel is drawn only when the form can be cancelled, and cancels")
  func formCancel() throws {
    let plain = try form().inspect()
    #expect(throws: (any Error).self) { try plain.find(button: L10n.string(.backupActionCancel)) }

    try form(cancellable: true).inspect().find(button: L10n.string(.backupActionCancel)).tap()
    #expect(taps.values == ["cancel"])
  }

  @Test("the entries are masked fields")
  func entriesAreSecure() throws {
    let tree = try form().inspect()

    #expect(try tree.findAll(ViewType.SecureField.self).count == 2)
    #expect(try tree.findAll(ViewType.TextField.self).isEmpty)
  }
}
