import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxTestSupport
import SwiftUI
import Testing
import ViewInspector

@testable import FeatureSettings
@testable import NyxDesignSystem

/// Settings, Privacy, Privacy level read through its view tree: the port of nyx-android's
/// `TorSettingsScreenTest`. The screen is driven through `TorSettingsViewModel` over the fake
/// repository.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct TorSettingsScreenTests {
  private let repository = FakeTorRepository()
  private let routes = FakeMediatorRouteRepository()
  private let registration = FakePushRegistrationRepository()
  private let backs = Recorder<Void>()
  private let bin = TorViewModelBin()
  private let relink = FakeRelinkService()

  private func viewModel(_ level: SetPrivacyLevelUseCase? = nil) -> TorSettingsViewModel {
    bin.keep(
      TorSettingsViewModel(
        observeState: ObserveTorStateUseCase(repository: repository),
        observeRoute: ObserveTorRouteUseCase(repository: repository),
        getBridges: GetTorBridgesUseCase(repository: repository),
        applyBridges: ApplyTorBridgesUseCase(repository: repository),
        startTor: StartTorUseCase(repository: repository),
        releaseTor: ReleaseTorUseCase(repository: repository),
        resetTor: ResetTorUseCase(repository: repository),
        observePrivacyLevel: ObservePrivacyLevelUseCase(repository: routes),
        isTorForAllAvailable: IsTorForAllAvailableUseCase(repository: routes),
        setPrivacyLevel: level ?? SetPrivacyLevelUseCase(routes: routes, push: registration),
        relink: relink, pinStepUp: PinStepUpTesting.stepUp()))
  }

  /// The screen over a view model that has appeared and shows `torState`.
  private func screen(
    showing torState: TorState = .off, level: PrivacyLevel? = nil,
    _ prepare: (TorSettingsViewModel) -> Void = { _ in }
  ) async -> (TorSettingsScreen, TorSettingsViewModel) {
    repository.set(torState)
    if let level { _ = await routes.setPrivacyLevel(level) }
    let vm = viewModel()
    vm.onAppear()
    _ = await waitUntil { vm.state.torState == torState }
    if let level { _ = await waitUntil { vm.state.privacyLevel == level } }
    prepare(vm)
    return (TorSettingsScreen(viewModel: vm, onBack: { backs.append(()) }), vm)
  }

  /// The Advanced screen over a view model that has appeared at Medium.
  private func advancedScreen(
    _ prepare: (TorSettingsViewModel) -> Void = { _ in }
  ) async -> (TorAdvancedScreen, TorSettingsViewModel) {
    let (_, vm) = await screen(level: .tor, prepare)
    return (TorAdvancedScreen(viewModel: vm, onBack: { backs.append(()) }), vm)
  }

  private func hasText(_ view: some View, _ text: String) -> Bool {
    (try? view.inspect().find(text: text)) != nil
  }

  @Test("should say that whistles always use maximum protection, at every level")
  func saysWhistlesAreAlwaysProtected() async throws {
    let (view, _) = await screen()
    let tree = try view.inspect()

    _ = try tree.find(text: L10n.string(.torSettingsSubtitle))
    #expect(
      try tree.find(text: L10n.string(.torSettingsWhen)).string()
        == "Whistles always use maximum protection, at every level.")
  }

  @Test("should show the Tor status above Standard only")
  func statusFollowsTheLevel() async throws {
    let (standard, _) = await screen(showing: .connected, level: .standard)
    #expect(!hasText(standard, "Connected"))

    let (medium, _) = await screen(showing: .connected, level: .tor)
    #expect(hasText(medium, "Connected"))
  }

  @Test(
    "should show each state of Tor in its own words",
    arguments: [
      (TorState.off, "Off"), (.connecting(percent: 42), "Connecting, 42%"),
      (.connected, "Connected"), (.failed(.other), "Not connected"),
    ])
  func statusInWords(torState: TorState, words: String) async throws {
    let (view, _) = await screen(showing: torState, level: .tor)

    let status = try view.inspect().find(text: words)

    #expect(try status.string() == words)
  }

  @Test("should say that Snowflake carries the connection, and that Nyx chose it")
  func statusNamesTheBridge() async throws {
    repository.set(route: TorRouteState(via: .snowflake))
    let (view, _) = await screen(showing: .connected, level: .tor)

    #expect(hasText(view, "Connected through Snowflake (automatic)"))
  }

  @Test(
    "should give a person something to do for each way Tor fails",
    arguments: [
      (TorFailure.offline, "This phone has no internet connection."),
      (
        .blocked, "Tor seems to be blocked on this network. Nyx keeps trying other ways to connect."
      ),
      (
        .clockSkewed, "The date or time on this phone is wrong. Correct it in the phone's settings."
      ),
      (
        .bridge,
        "The bridge could not start. If you saved bridge lines, check them or remove them."
      ),
      (.unavailable, "Tor could not start on this phone."),
      (.other, "Something went wrong. Try again in a moment."),
    ])
  func reasonForEachFailure(failure: TorFailure, reason: String) async throws {
    let (view, _) = await screen(showing: .failed(failure), level: .tor)

    #expect(try view.inspect().find(text: reason).string() == reason)
  }

  @Test("should give no reason for a state that did not fail")
  func noReasonWithoutAFailure() async throws {
    let (view, _) = await screen(showing: .connected, level: .tor)

    for failure in TorFailure.allCases {
      let reason = TorSettingsCopy.reason(failure, route: TorRouteState(), hasLines: false)
      #expect(!hasText(view, reason))
    }
  }

  @Test("should show only the webtunnel field in the bridges group: no status card, no switch")
  func bridgeSection() async throws {
    let (view, _) = await advancedScreen()
    let tree = try view.inspect()

    _ = try tree.find(text: L10n.string(.torBridgeLinesLabel))
    _ = try tree.find(text: L10n.string(.torBridgeLinesDescription))
    _ = try tree.find(ViewType.TextField.self)
    #expect(!hasText(view, "Always use a bridge"))
  }

  @Test("should show Apply only while the lines differ from what is saved")
  func applyOnlyWhenDirty() async throws {
    let (view, vm) = await advancedScreen()
    #expect(!hasText(view, L10n.string(.torApply)))

    vm.onLinesChanged("webtunnel 192.0.2.5:443 \(String(repeating: "1", count: 40))")

    #expect(hasText(view, L10n.string(.torApply)))
  }

  @Test("should offer Snowflake instead when saved bridges cannot be reached, and only then")
  func useSnowflakeOffer() async throws {
    repository.stub { $0.bridges = { TorBridgeConfig(webtunnelLines: "x") } }
    let (view, _) = await screen(showing: .connecting(percent: 0), level: .tor)
    #expect(!hasText(view, L10n.string(.torBridgeUseSnowflake)))

    repository.set(route: TorRouteState(via: .webtunnel, unreachable: true))

    #expect(await waitUntil { hasText(view, L10n.string(.torBridgeUseSnowflake)) })
  }

  @Test("should show the error under the field only when the lines were refused")
  func errorOnlyWhenRefused() async throws {
    repository.stub { $0.applyBridges = { _ in throw InvalidTorBridgesError() } }
    let (view, vm) = await advancedScreen { $0.onLinesChanged("bad line") }
    let error = L10n.string(.torBridgeLinesError)
    #expect(!hasText(view, error))

    vm.onApplyClicked()
    #expect(await waitUntil { vm.state.linesInvalid })

    #expect(try view.inspect().find(text: error).string() == error)
  }

  @Test("should say what a finished action did, and that a failure did not")
  func noticeSaysWhatHappened() async throws {
    let (view, vm) = await advancedScreen()
    vm.onLinesChanged("webtunnel 192.0.2.5:443 \(String(repeating: "1", count: 40))")
    vm.onApplyClicked()
    #expect(await waitUntil { vm.state.notice == .linesSaved })
    #expect(
      try view.inspect().find(text: L10n.string(.torNoticeApplied)).string()
        == "Bridge lines saved.")

    repository.stub { $0.applyBridges = { _ in throw StoreFailure() } }
    vm.onLinesChanged("other")
    vm.onApplyClicked()
    #expect(await waitUntil { vm.state.notice == .failed })
    #expect(try view.inspect().find(text: L10n.string(.torNoticeFailed)).string() != "")
  }

  @Test("should offer the three levels with what each gains and gives up, and report a tap")
  func levels() async throws {
    let (view, vm) = await screen()
    let tree = try view.inspect()
    for level in PrivacyLevel.allCases {
      _ = try tree.find(button: TorSettingsCopy.label(level))
      _ = try tree.find(text: TorSettingsCopy.description(level))
    }
    #expect(
      try tree.find(button: TorSettingsCopy.label(.standard)).accessibilityValue().string() == "")

    try tree.find(button: TorSettingsCopy.label(.tor)).tap()

    #expect(await waitUntil { vm.state.privacyLevel == .tor })
    #expect(routes.calls == [.tor])
  }

  @Test("should ask before maximum is entered, naming what it costs, and confirm or cancel")
  func maximumSheet() async throws {
    let need = RelinkNeed(devices: [
      RelinkDevice(id: "d1", name: "Tablet"), RelinkDevice(id: "d2", name: "Mac"),
    ])
    relink.set(need)
    let (view, vm) = await screen()

    try view.inspect().find(button: TorSettingsCopy.label(.maximum)).tap()

    #expect(await waitUntil { vm.state.pendingLevel == .maximum })
    let warning = try #require(TorSettingsCopy.relink(need))
    #expect(warning.contains("Tablet, Mac"))
    _ = try view.inspect().find(text: warning)
    #expect(routes.calls.isEmpty)
    for line in TorSettingsCopy.anonymityLines(entering: true) {
      _ = try view.inspect().find(text: L10n.string(line))
    }
    try view.inspect().find(button: L10n.string(.torForAllCancel)).tap()
    #expect(vm.state.pendingLevel == nil)

    relink.set(RelinkNeed())
    vm.onPrivacyLevelSelected(.maximum)
    #expect(await waitUntil { vm.state.pendingLevel == .maximum })
    try view.inspect().find(button: L10n.string(.maxAnonTurnOn)).tap()

    #expect(await waitUntil { vm.state.privacyLevel == .maximum })
  }

  @Test("a linked device that asks chat by chat is told what a move takes from it")
  func linkedCost() {
    let lines = TorSettingsCopy.anonymityLines(entering: true, asksByChat: true)

    #expect(lines.contains(.maxAnonymityCostExistingLinked))
    #expect(!lines.contains(.maxAnonSheetMoving))
    #expect(
      !TorSettingsCopy.anonymityLines(entering: true).contains(.maxAnonymityCostExistingLinked))
  }

  @Test("should ask before maximum is left, and say what stays")
  func leavingMaximumSheet() async throws {
    _ = await routes.setPrivacyLevel(.maximum)
    let (view, vm) = await screen()
    #expect(await waitUntil { vm.state.privacyLevel == .maximum })

    vm.onPrivacyLevelSelected(.standard)

    #expect(await waitUntil { vm.state.pendingLevel == .standard })
    _ = try view.inspect().find(text: L10n.string(.maxAnonOffNote))
    _ = try view.inspect().find(button: L10n.string(.torForAllTurnOff))
  }

  @Test("should say where to lower the level on a linked device, and close")
  func lowerOnMainSheet() async throws {
    let useCase = SetPrivacyLevelUseCase(routes: routes, push: registration)
    useCase.setRole { .linked(mainLevel: .maximum) }
    _ = await routes.setPrivacyLevel(.maximum)
    let vm = viewModel(useCase)
    vm.onAppear()
    #expect(await waitUntil { vm.state.privacyLevel == .maximum })
    let view = TorSettingsScreen(viewModel: vm, onBack: {})

    vm.onPrivacyLevelSelected(.tor)

    #expect(await waitUntil { vm.state.showLowerOnMain })
    _ = try view.inspect().find(text: L10n.string(.privacyLowerOnMain))
    try view.inspect().find(button: L10n.string(.buttonClose)).tap()
    #expect(!vm.state.showLowerOnMain)
  }

  @Test("should open the Advanced screen from its row")
  func advancedRowOpens() async throws {
    let (_, vm) = await screen(level: .tor)
    let opened = Recorder<Void>()
    let view = TorSettingsScreen(viewModel: vm, onBack: {}, onOpenAdvanced: { opened.append(()) })

    try view.inspect().find(button: L10n.string(.settingsAdvancedSection)).tap()

    #expect(opened.values.count == 1)
    #expect(!hasText(view, L10n.string(.torBridgeLinesLabel)))
    #expect(!hasText(view, L10n.string(.torResetTitle)))
  }

  @Test(
    "should show Advanced at Medium and Maximum only, and follow the level while the screen is open"
  )
  func advancedFollowsTheLevel() async throws {
    let (view, vm) = await screen(level: .standard)
    let advanced = L10n.string(.settingsAdvancedSection)
    #expect(!hasText(view, advanced))
    #expect(!hasText(view, L10n.string(.torResetTitle)))

    _ = await routes.setPrivacyLevel(.tor)
    #expect(await waitUntil { vm.state.privacyLevel == .tor })
    #expect(hasText(view, advanced))

    _ = await routes.setPrivacyLevel(.maximum)
    #expect(await waitUntil { vm.state.privacyLevel == .maximum })
    #expect(hasText(view, advanced))

    _ = await routes.setPrivacyLevel(.standard)
    #expect(await waitUntil { vm.state.privacyLevel == .standard })
    #expect(!hasText(view, advanced))
    #expect(!hasText(view, L10n.string(.torResetTitle)))
  }

  @Test("should call saved lines this build cannot read unreachable and offer Snowflake instead")
  func unreadableLinesOfferSnowflake() async throws {
    repository.stub { $0.bridges = { throw UnreadableTorBridgesError() } }

    let (view, _) = await screen(level: .tor)

    #expect(hasText(view, L10n.string(.torBridgeUseSnowflake)))
    #expect(hasText(view, L10n.string(.torFailureBridge)))
  }

  @Test("should offer no levels when the build has no onion address")
  func noLevelsWithoutOnion() async throws {
    let hidden = FakeMediatorRouteRepository(isAvailable: false)
    let vm = bin.keep(
      TorSettingsViewModel(
        observeState: ObserveTorStateUseCase(repository: repository),
        observeRoute: ObserveTorRouteUseCase(repository: repository),
        getBridges: GetTorBridgesUseCase(repository: repository),
        applyBridges: ApplyTorBridgesUseCase(repository: repository),
        startTor: StartTorUseCase(repository: repository),
        releaseTor: ReleaseTorUseCase(repository: repository),
        resetTor: ResetTorUseCase(repository: repository),
        observePrivacyLevel: ObservePrivacyLevelUseCase(repository: hidden),
        isTorForAllAvailable: IsTorForAllAvailableUseCase(repository: hidden),
        setPrivacyLevel: SetPrivacyLevelUseCase(routes: hidden, push: registration),
        relink: relink, pinStepUp: PinStepUpTesting.stepUp()))
    vm.onAppear()
    let view = TorSettingsScreen(viewModel: vm, onBack: {})

    #expect(!hasText(view, TorSettingsCopy.label(.maximum)))
  }

  @Test("should ask before it resets, and reset nothing by the tap on the row")
  func resetAsksFirst() async throws {
    let (view, vm) = await advancedScreen()
    let title = L10n.string(.torResetConfirmTitle)
    #expect(!hasText(view, title))

    try view.inspect().find(button: L10n.string(.torResetTitle)).tap()

    #expect(vm.state.showResetConfirm)
    #expect(repository.calls == [.start], "only the screen's own start, no reset")
    _ = try view.inspect().find(text: title)
  }

  @Test("should name what the reset does, and confirm or dismiss it once")
  func resetSheet() async throws {
    let (view, vm) = await advancedScreen { $0.onResetClicked() }
    let tree = try view.inspect()
    _ = try tree.find(text: L10n.string(.torResetConfirmMessage))

    try tree.find(button: L10n.string(.torResetCancel)).tap()
    #expect(!vm.state.showResetConfirm)
    #expect(repository.calls == [.start], "only the screen's own start, no reset")

    vm.onResetClicked()
    try view.inspect().find(button: L10n.string(.torResetConfirm)).tap()

    #expect(await waitUntil { repository.calls == [.start, .reset] })
  }

  @Test("should go back when the arrow is tapped")
  func arrowGoesBack() async throws {
    let (view, _) = await screen()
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

  private struct StoreFailure: Error {}
}
