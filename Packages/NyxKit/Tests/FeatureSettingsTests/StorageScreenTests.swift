import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxTestSupport
import SwiftUI
import Testing
import ViewInspector

@testable import FeatureSettings
@testable import NyxDesignSystem

/// Settings, Storage read through its view tree, which `SettingsUITests` read on the simulator
/// after the row's tap: the subtitle, the actions once the usage is read, and the arrow back. The
/// screen is driven through `StorageViewModel` over the fakes of `StorageFixture`; no test boots
/// the app.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct StorageScreenTests {
  private let fixture = StorageFixture()
  private let backs = Recorder<Void>()
  private let chats = Recorder<String>()

  private func screen(_ viewModel: StorageViewModel) -> StorageScreen {
    StorageScreen(
      viewModel: viewModel, onBack: { backs.append(()) },
      onOpenChat: { chats.append($0) })
  }

  @Test("should show the subtitle while it reads, and the actions only once the usage is read")
  func actionsComeWithTheUsage() async throws {
    let viewModel = fixture.makeStorageViewModel()
    let view = screen(viewModel)

    let loading = try view.inspect()
    _ = try loading.find(text: L10n.string(.storageSubtitle))
    #expect(throws: (any Error).self) {
      try loading.find(text: L10n.string(.storageActionsTitle))
    }

    viewModel.refresh()
    await advanceUntilIdle(viewModel)

    let loaded = try view.inspect()
    _ = try loaded.find(text: L10n.string(.storageActionsTitle))
    _ = try loaded.find(button: L10n.string(.storageDeleteMedia))
    _ = try loaded.find(button: L10n.string(.storageAutoDeleteTitle))
  }

  @Test("should list the chat that uses space, and open it from its row")
  func chatRowOpensTheChat() async throws {
    let view = screen(await fixture.loadedStorageViewModel())

    try view.inspect().find(button: StorageFixture.chat.name).tap()

    #expect(chats.values == [StorageFixture.chat.conversationId])
  }

  @Test("should go back when the arrow is tapped")
  func arrowGoesBack() async throws {
    let view = screen(await fixture.loadedStorageViewModel())
    let back = try view.inspect().find(
      ViewType.Button.self,
      where: { button in
        (try? button.labelView().find(
          NyxIconView.self,
          where: { try $0.actualView().label == L10n.string(.settingsContentDescBack) }
        )) != nil
      })

    try back.tap()

    #expect(backs.values.count == 1)
  }
}

@MainActor
struct StorageChatRowTextTests {
  @Test("a chat row's subtitle is its message count alone, the size being the trailing value")
  func subtitleHasNoSize() {
    #expect(!StorageCopy.messageCount(46).contains("MB"))
  }
}
