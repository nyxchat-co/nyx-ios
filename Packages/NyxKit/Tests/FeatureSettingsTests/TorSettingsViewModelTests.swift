import NyxTestSupport
import Testing

@testable import FeatureSettings
@testable import NyxDomain

/// Settings, Privacy, Privacy level: the port of nyx-android's `TorSettingsViewModelTest`. Reset and the
/// release cannot fail here as they can on Android, so those tests have no counterpart.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct TorSettingsViewModelTests {
  private struct Failure: Error {}

  nonisolated static let line = "webtunnel 192.0.2.5:443 \(String(repeating: "1", count: 40))"

  private let repository = FakeTorRepository()
  private let routes = FakeMediatorRouteRepository()
  private let registration = FakePushRegistrationRepository()
  private let sink = RecordingLogSink()
  private let relink = FakeRelinkService()
  private let bin = TorViewModelBin()

  private func viewModel() -> TorSettingsViewModel { viewModel(over: routes) }

  private func viewModel(
    over routes: FakeMediatorRouteRepository, level: SetPrivacyLevelUseCase? = nil
  ) -> TorSettingsViewModel {
    bin.keep(
      BaseViewModel.$testLogSink.withValue(sink) {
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
          setPrivacyLevel: level ?? setPrivacyLevel(routes),
          relink: relink, pinStepUp: PinStepUpTesting.stepUp())
      })
  }

  private func setPrivacyLevel(_ routes: FakeMediatorRouteRepository) -> SetPrivacyLevelUseCase {
    SetPrivacyLevelUseCase(routes: routes, push: registration)
  }

  /// A view model that has appeared and whose calls have all finished.
  private func appeared(expecting calls: [FakeTorRepository.Call] = []) async
    -> TorSettingsViewModel
  {
    let vm = viewModel()
    vm.onAppear()
    #expect(await waitUntil { repository.calls == calls })
    await settle()
    #expect(repository.calls == calls)
    return vm
  }

  private func saved(_ config: TorBridgeConfig) {
    repository.stub { $0.bridges = { config } }
  }

  // MARK: Opening

  @Test(
    "every state of Tor is the state of the screen",
    arguments: [
      TorState.off, .connecting(percent: 40), .connected, .failed(.blocked),
    ])
  func torStateIsShown(torState: TorState) async {
    repository.set(torState)
    let vm = viewModel()

    vm.onAppear()

    #expect(await waitUntil { vm.state.torState == torState })
  }

  @Test("the screen starts from the saved choice, and building it reads nothing")
  func startsFromTheSavedChoice() async {
    saved(TorBridgeConfig(webtunnelLines: Self.line))
    let vm = viewModel()
    #expect(!vm.state.hasSavedLines)

    vm.onAppear()

    #expect(vm.state.hasSavedLines)
    #expect(vm.state.webtunnelLines == Self.line)
    #expect(!vm.state.linesDirty)
  }

  @Test("opening at Standard starts nothing")
  func standardOpeningStartsNothing() async {
    _ = await appeared()
  }

  @Test(
    "opening above Standard asks for a start whatever Tor is doing, once however often the screen appears",
    arguments: [TorState.off, .connecting(percent: 5), .connected, .failed(.offline)])
  func openingStartsTor(torState: TorState) async {
    _ = await routes.setPrivacyLevel(.tor)
    repository.set(torState)
    let vm = await appeared(expecting: [.start])

    vm.onAppear()
    await settle()

    #expect(repository.calls == [.start])
  }

  @Test("a choice that cannot be read starts nothing and says so")
  func unreadableChoiceStartsNothing() async {
    repository.stub { $0.bridges = { throw Failure() } }
    let vm = viewModel()

    vm.onAppear()

    #expect(vm.state.notice == .failed)
    #expect(await waitUntil { sink.messages.contains { $0.contains("were not read") } })
    #expect(repository.calls.isEmpty)
  }

  @Test("a start that fails is logged and leaves the screen usable")
  func failedStartIsLogged() async {
    _ = await routes.setPrivacyLevel(.tor)
    repository.stub { $0.start = { throw Failure() } }

    let vm = await appeared(expecting: [.start])

    #expect(await waitUntil { sink.messages.contains("Tor could not be asked to start: Failure") })
    #expect(vm.state.notice == nil)
    #expect(!vm.state.isApplying)
  }

  @Test("at Standard the screen starts no Tor, even with a bridge saved, and Apply only saves")
  func standardStartsNothing() async {
    repository.set(.connected)
    let vm = await appeared()

    vm.onLinesChanged(Self.line)
    vm.onApplyClicked()
    #expect(await waitUntil { vm.state.notice == .linesSaved && !vm.state.isApplying })
    vm.clear()
    await settle()

    #expect(
      repository.calls == [.applyBridges(TorBridgeConfig(webtunnelLines: Self.line))])
  }

  @Test("a change of level while the screen is open starts Tor or ends its hold to match")
  func levelChangeMatchesTheHold() async {
    _ = await appeared()

    _ = await routes.setPrivacyLevel(.tor)
    #expect(await waitUntil { repository.calls == [.start] })

    _ = await routes.setPrivacyLevel(.standard)
    #expect(await waitUntil { repository.calls == [.start, .release] })
  }

  // MARK: Leaving

  @Test("leaving the screen releases its hold on Tor, once, and starts nothing")
  func leavingReleases() async {
    _ = await routes.setPrivacyLevel(.tor)
    let vm = await appeared(expecting: [.start])

    vm.clear()
    vm.clear()

    #expect(await waitUntil { repository.calls == [.start, .release] })
  }

  @Test("leaving a screen that asked Tor for nothing releases nothing")
  func leavingWithNoHold() async {
    let vm = await appeared()

    vm.clear()
    await settle()

    #expect(repository.calls.isEmpty)
  }

  @Test("a start that had not run when the screen was left never runs")
  func startNotYetRunNeverRuns() async {
    _ = await routes.setPrivacyLevel(.tor)
    let vm = viewModel()

    vm.onAppear()
    vm.clear()
    await settle()

    #expect(repository.calls.isEmpty)
  }

  @Test("a start in flight when the screen is left is released after it, once")
  func startInFlightIsReleasedAfter() async {
    _ = await routes.setPrivacyLevel(.tor)
    let gate = TestGate()
    repository.stub { $0.start = { try await gate.wait() } }
    let vm = viewModel()
    vm.onAppear()
    #expect(await waitUntil { repository.calls == [.start] })

    vm.clear()
    await settle()
    #expect(repository.calls == [.start], "the release waits for the start")

    gate.open()

    #expect(await waitUntil { repository.calls == [.start, .release] })
  }

  @Test("an apply in flight when the screen is left runs to its end, and the hold goes after it")
  func applyInFlightRunsToItsEnd() async {
    _ = await routes.setPrivacyLevel(.tor)
    let gate = TestGate()
    repository.stub { $0.applyBridges = { _ in try await gate.wait() } }
    let vm = await appeared(expecting: [.start])
    vm.onLinesChanged(Self.line)
    vm.onApplyClicked()
    let config = TorBridgeConfig(webtunnelLines: Self.line)
    #expect(await waitUntil { repository.calls.last == .applyBridges(config) })

    vm.clear()
    gate.open()

    #expect(await waitUntil { repository.calls == [.start, .applyBridges(config), .release] })
    #expect(vm.state.notice == .linesSaved)
  }

  // MARK: The privacy level

  @Test("the selector follows the stored level, and a build with no onion address hides it")
  func selectorFollowsTheLevel() async {
    let vm = viewModel()
    vm.onAppear()
    #expect(vm.state.torForAllAvailable)
    #expect(await waitUntil { vm.state.privacyLevel == .standard })

    _ = await routes.setPrivacyLevel(.maximum)
    #expect(await waitUntil { vm.state.privacyLevel == .maximum })

    let hidden = FakeMediatorRouteRepository(isAvailable: false)
    let unavailable = viewModel(over: hidden)
    unavailable.onAppear()
    unavailable.onPrivacyLevelSelected(.maximum)
    #expect(!unavailable.state.torForAllAvailable)
    #expect(hidden.calls.isEmpty)
  }

  @Test("a level is applied once, and the same level again does nothing")
  func levelIsAppliedOnce() async {
    let vm = viewModel()
    vm.onAppear()

    vm.onPrivacyLevelSelected(.standard)
    vm.onPrivacyLevelSelected(.tor)
    vm.onPrivacyLevelSelected(.maximum)

    #expect(await waitUntil { vm.state.privacyLevel == .tor && !vm.state.isSwitchingRoute })
    #expect(routes.calls == [.tor])
    #expect(vm.state.notice == nil)
  }

  @Test("a raise that unlinks a device asks for the PIN, and a prompt closed changes nothing")
  func unlinkAsksForThePin() async {
    relink.set(RelinkNeed(devices: [RelinkDevice(id: "d1", name: "Tablet")]))
    let level = setPrivacyLevel(routes)
    level.setRelink { [relink] in relink }
    let vm = viewModel(over: routes, level: level)
    vm.onAppear()
    vm.onPrivacyLevelSelected(.maximum)
    #expect(await waitUntil { vm.state.pendingLevel == .maximum })
    #expect(vm.state.relink.devices.map(\.name) == ["Tablet"])

    vm.onLevelConfirmed()
    #expect(vm.stepUp.state != nil)
    vm.stepUp.dismiss()
    #expect(vm.state.pendingLevel == .maximum)
    #expect(routes.calls.isEmpty && relink.owed.isEmpty)

    vm.onLevelConfirmed()
    #expect(await PinStepUpTesting.pass(vm.stepUp))
    #expect(await waitUntil { vm.state.privacyLevel == .maximum && !vm.state.isSwitchingRoute })
    #expect(relink.owed == ["d1"])
  }

  @Test("a raise whose devices cannot be read asks nothing and says it failed")
  func unreadDevicesStopTheRaise() async {
    relink.failReads()
    let vm = viewModel()
    vm.onAppear()

    vm.onPrivacyLevelSelected(.maximum)

    #expect(await waitUntil { vm.state.notice == .failed })
    #expect(vm.state.pendingLevel == nil && routes.calls.isEmpty)
  }

  enum Refusal { case raiseUnstored, lowerFails, raiseFails }

  @Test(
    "what a change could not do is told, and the level is the one that holds",
    arguments: [
      (
        PrivacyLevel.standard, PrivacyLevel.tor, Refusal.raiseUnstored,
        TorSettingsNotice.routeNotSaved, PrivacyLevel.tor
      ),
      (.tor, .standard, .lowerFails, .routeNotChanged, .tor),
      (.standard, .maximum, .raiseFails, .routeNotChanged, .standard),
    ])
  func changeNotices(
    from: PrivacyLevel, to: PrivacyLevel, refusal: Refusal, notice: TorSettingsNotice,
    level: PrivacyLevel
  ) async {
    let routes = FakeMediatorRouteRepository(level: from)
    switch refusal {
    case .raiseUnstored: routes.raiseUnstored(true)
    case .lowerFails: routes.lowerFails(true)
    case .raiseFails: routes.raiseFails(true)
    }
    let vm = viewModel(over: routes)
    vm.onAppear()
    #expect(await waitUntil { vm.state.privacyLevel == from })

    vm.onPrivacyLevelSelected(to)
    if to.maxAnonymity { #expect(await waitUntil { vm.state.pendingLevel == to }) }
    vm.onLevelConfirmed()

    #expect(await waitUntil { vm.state.notice == notice && !vm.state.isSwitchingRoute })
    #expect(await waitUntil { vm.state.privacyLevel == level })
  }

  @Test(
    "a move into or out of maximum asks first, and the others change at once",
    arguments: [
      (PrivacyLevel.standard, PrivacyLevel.tor, false), (.tor, .standard, false),
      (.standard, .maximum, true), (.tor, .maximum, true),
      (.maximum, .tor, true), (.maximum, .standard, true),
    ])
  func maximumAsksFirst(from: PrivacyLevel, to: PrivacyLevel, asks: Bool) async {
    let routes = FakeMediatorRouteRepository(level: from)
    let vm = viewModel(over: routes)
    vm.onAppear()
    #expect(await waitUntil { vm.state.privacyLevel == from })

    vm.onPrivacyLevelSelected(to)

    if asks {
      #expect(await waitUntil { vm.state.pendingLevel == to })
      #expect(routes.calls.isEmpty)
      vm.onLevelDismissed()
      #expect(vm.state.pendingLevel == nil)
      #expect(routes.calls.isEmpty)
      vm.onPrivacyLevelSelected(to)
      #expect(await waitUntil { vm.state.pendingLevel == to })
      vm.onLevelConfirmed()
    } else {
      #expect(vm.state.pendingLevel == nil)
    }
    #expect(await waitUntil { vm.state.privacyLevel == to && !vm.state.isSwitchingRoute })
    #expect(routes.calls == [to])
  }

  @Test(
    "a linked device that picks a level below its main device's is told where to lower it",
    arguments: [(PrivacyLevel.maximum, PrivacyLevel.tor), (.tor, .standard)])
  func belowMain(from: PrivacyLevel, to: PrivacyLevel) async {
    let routes = FakeMediatorRouteRepository(level: from)
    let level = setPrivacyLevel(routes)
    level.setRole { .linked(mainLevel: .maximum) }
    let vm = viewModel(over: routes, level: level)
    vm.onAppear()
    #expect(await waitUntil { vm.state.privacyLevel == from })

    vm.onPrivacyLevelSelected(to)

    #expect(await waitUntil { vm.state.showLowerOnMain })
    #expect(vm.state.pendingLevel == nil && vm.state.notice == nil)
    #expect(routes.calls.isEmpty)
    vm.onLowerOnMainDismissed()
    #expect(!vm.state.showLowerOnMain)
  }

  // MARK: Choosing and applying

  @Test("Apply is for a draft that differs from the saved text, and nothing is kept before it")
  func applyIsForADraft() async {
    saved(TorBridgeConfig(webtunnelLines: Self.line))
    let vm = await appeared()
    #expect(!vm.state.linesDirty)

    vm.onLinesChanged("  \(Self.line)\n ")
    #expect(!vm.state.linesDirty, "the trim is not a change")
    vm.onLinesChanged("other")
    #expect(vm.state.linesDirty)

    #expect(repository.calls.isEmpty)
  }

  @Test("apply saves the lines and the saved text becomes the draft")
  func applySavesTheLines() async {
    let vm = await appeared()
    vm.onLinesChanged(Self.line)

    vm.onApplyClicked()

    #expect(await waitUntil { vm.state.notice == .linesSaved && !vm.state.isApplying })
    #expect(repository.calls == [.applyBridges(TorBridgeConfig(webtunnelLines: Self.line))])
    #expect(!vm.state.linesDirty)
    #expect(vm.state.hasSavedLines)
  }

  @Test("clearing the lines and applying says they are removed")
  func blankApplyRemovesTheLines() async {
    saved(TorBridgeConfig(webtunnelLines: Self.line))
    let vm = await appeared()
    vm.onLinesChanged("")

    vm.onApplyClicked()

    #expect(await waitUntil { vm.state.notice == .linesRemoved && !vm.state.isApplying })
    #expect(!vm.state.hasSavedLines)
  }

  @Test(
    "a line that is refused shows an inline error, saves nothing, and clears when the text changes")
  func refusedLinesShowAnError() async {
    repository.stub { $0.applyBridges = { _ in throw InvalidTorBridgesError() } }
    let vm = await appeared()
    vm.onLinesChanged("bad line")

    vm.onApplyClicked()

    #expect(await waitUntil { vm.state.linesInvalid && !vm.state.isApplying })
    #expect(vm.state.notice == nil)
    #expect(vm.state.linesDirty)
    vm.onLinesChanged("other")
    #expect(!vm.state.linesInvalid)
  }

  @Test("an apply whose reroute failed after the save shows the lines the store holds")
  func applyShowsTheStoreAfterFailedReroute() async {
    let vm = await appeared()
    repository.stub {
      $0.applyBridges = { _ in throw Failure() }
      $0.bridges = { TorBridgeConfig(webtunnelLines: Self.line) }
    }
    vm.onLinesChanged(Self.line)

    vm.onApplyClicked()

    #expect(await waitUntil { vm.state.notice == .failed && !vm.state.isApplying })
    #expect(vm.state.hasSavedLines)
    #expect(!vm.state.linesDirty)
  }

  @Test(
    "saved lines this build cannot read are unreachable, start nothing at Standard and keep the draft empty"
  )
  func unreadableLinesAreUnreachable() async {
    repository.stub { $0.bridges = { throw UnreadableTorBridgesError() } }
    let vm = viewModel()

    vm.onAppear()

    #expect(vm.state.savedLinesUnreadable)
    #expect(vm.state.hasSavedLines)
    #expect(vm.state.notice == nil)
    #expect(vm.state.webtunnelLines.isEmpty)
  }

  @Test("Use Snowflake instead clears unreadable lines, and only when it is tapped")
  func useSnowflakeClearsUnreadableLines() async {
    repository.stub { $0.bridges = { throw UnreadableTorBridgesError() } }
    let vm = await appeared()
    #expect(repository.calls.isEmpty)

    vm.onUseSnowflakeClicked()

    #expect(await waitUntil { !vm.state.savedLinesUnreadable && !vm.state.isApplying })
    #expect(repository.calls == [.applyBridges(TorBridgeConfig())])
    #expect(!vm.state.hasSavedLines)
  }

  @Test("Use Snowflake instead removes the saved lines, and only when it is tapped")
  func useSnowflakeInstead() async {
    saved(TorBridgeConfig(webtunnelLines: Self.line))
    let vm = await appeared()
    await settle()
    #expect(repository.calls.isEmpty)

    vm.onUseSnowflakeClicked()

    #expect(await waitUntil { vm.state.notice == .linesRemoved && !vm.state.isApplying })
    #expect(repository.calls == [.applyBridges(TorBridgeConfig())])
    #expect(vm.state.webtunnelLines.isEmpty)
  }

  @Test("an apply that fails says so and can be tried again")
  func failedApplyCanBeRetried() async {
    repository.stub { $0.applyBridges = { _ in throw Failure() } }
    let vm = await appeared()
    vm.onLinesChanged(Self.line)

    vm.onApplyClicked()
    #expect(await waitUntil { vm.state.notice == .failed && !vm.state.isApplying })
    repository.stub { $0.applyBridges = { _ in } }
    vm.onApplyClicked()

    #expect(await waitUntil { vm.state.notice == .linesSaved && !vm.state.isApplying })
  }

  @Test("a second press while the first apply runs does nothing")
  func secondApplyIsIgnored() async {
    let gate = TestGate()
    repository.stub { $0.applyBridges = { _ in try await gate.wait() } }
    let vm = await appeared()
    vm.onLinesChanged(Self.line)
    vm.onApplyClicked()
    #expect(await waitUntil { repository.calls.count == 1 })

    vm.onApplyClicked()
    gate.open()

    #expect(await waitUntil { !vm.state.isApplying })
    #expect(repository.calls.count == 1)
  }

  @Test("the route follows the repository")
  func routeFollowsTheRepository() async {
    let vm = await appeared()

    repository.set(route: TorRouteState(via: .snowflake))

    #expect(await waitUntil { vm.state.route == TorRouteState(via: .snowflake) })
  }

  // MARK: Reset

  @Test("reset asks first and wipes nothing until it is confirmed")
  func resetAsksFirst() async {
    let vm = await appeared()

    vm.onResetClicked()
    #expect(vm.state.showResetConfirm)
    vm.onResetDismissed()

    #expect(!vm.state.showResetConfirm)
    await settle()
    #expect(repository.calls.isEmpty)
  }

  @Test("a confirmed reset wipes once and says so")
  func confirmedResetWipes() async {
    let vm = await appeared()
    vm.onResetClicked()

    vm.onResetConfirmed()
    vm.onResetConfirmed()

    #expect(await waitUntil { vm.state.notice == .reset && !vm.state.isResetting })
    #expect(!vm.state.showResetConfirm)
    #expect(repository.calls == [.reset])
  }

  @Test("a confirmed reset still finishes when the screen goes away")
  func resetFinishesAfterLeaving() async {
    let gate = TestGate()
    repository.stub { $0.reset = { try? await gate.wait() } }
    let vm = await appeared()
    vm.onResetConfirmed()
    #expect(await waitUntil { repository.calls == [.reset] })

    vm.clear()
    gate.open()

    #expect(await waitUntil { vm.state.notice == .reset && !vm.state.isResetting })
  }

  @Test("the state prints no bridge line")
  func statePrintsNoLine() {
    let state = TorSettingsUiState(webtunnelLines: "\(Self.line)\n\n\(Self.line)")

    #expect(!"\(state)".contains("192.0.2.5"))
    #expect("\(state)".contains("lines=2"))
  }

  /// Gives the calls that were asked the time to run, for a test that expects none to have.
  private func settle() async {
    for _ in 0..<50 { await Task.yield() }
  }
}
