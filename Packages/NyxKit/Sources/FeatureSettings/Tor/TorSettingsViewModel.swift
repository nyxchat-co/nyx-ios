import Foundation
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import Observation

/// What a finished action tells the person.
public enum TorSettingsNotice: Sendable, Hashable {
  /// The webtunnel lines are saved.
  case linesSaved
  /// The webtunnel lines are removed: Nyx uses Snowflake when it needs a bridge.
  case linesRemoved
  /// Tor's saved state is deleted.
  case reset
  /// The action did not finish.
  case failed
  /// Going to a lower privacy level could not be stored, so the level stays as it was.
  case routeNotChanged
  /// The new level holds for this run of the app, but could not be stored: a restart would start on
  /// the old one.
  case routeNotSaved
}

/// What the Tor screen shows: nyx-android's `TorSettingsUiState`. `webtunnelLines` is the text of
/// the field and a draft, saved only by Apply; `linesDirty` says the draft differs from the saved
/// text. The description leaves the lines out, since a bridge address is not for a log line.
public struct TorSettingsUiState: Sendable, Hashable, CustomStringConvertible {
  public var torState: TorState
  public var webtunnelLines: String
  /// The draft, trimmed, differs from the saved text, trimmed.
  public var linesDirty: Bool
  /// Webtunnel lines are saved.
  public var hasSavedLines: Bool
  /// Lines are saved that this build cannot read: they count as unreachable, and nothing else
  /// replaces them.
  public var savedLinesUnreadable: Bool
  public var route: TorRouteState
  /// The text of the field was refused by Apply and has not changed since.
  public var linesInvalid: Bool
  public var isApplying: Bool
  public var showResetConfirm: Bool
  public var isResetting: Bool
  public var notice: TorSettingsNotice?
  /// The level in force.
  public var privacyLevel: PrivacyLevel
  /// This build carries a mediator onion address, so the levels above standard can be offered;
  /// without one the selector is hidden.
  public var torForAllAvailable: Bool
  /// A change of the level is being made.
  public var isSwitchingRoute: Bool
  /// The level waiting for a confirmation: only a move into or out of maximum asks.
  public var pendingLevel: PrivacyLevel?
  /// A linked device picked a level below its main device's: the screen says where to lower it
  /// first.
  public var showLowerOnMain: Bool
  /// What the raise to maximum that waits asks of the devices linked below it.
  public var relink = RelinkNeed()
  /// How far the move of the chats between the main account and mailboxes is, for the progress card.
  public var moveProgress: MailboxMigrationProgress?

  public init(
    torState: TorState = .off,
    webtunnelLines: String = "",
    linesDirty: Bool = false,
    hasSavedLines: Bool = false,
    savedLinesUnreadable: Bool = false,
    route: TorRouteState = TorRouteState(),
    linesInvalid: Bool = false,
    isApplying: Bool = false,
    showResetConfirm: Bool = false,
    isResetting: Bool = false,
    notice: TorSettingsNotice? = nil,
    privacyLevel: PrivacyLevel = .standard,
    torForAllAvailable: Bool = false,
    isSwitchingRoute: Bool = false,
    pendingLevel: PrivacyLevel? = nil,
    showLowerOnMain: Bool = false,
    moveProgress: MailboxMigrationProgress? = nil
  ) {
    self.torState = torState
    self.webtunnelLines = webtunnelLines
    self.linesDirty = linesDirty
    self.hasSavedLines = hasSavedLines
    self.savedLinesUnreadable = savedLinesUnreadable
    self.route = route
    self.linesInvalid = linesInvalid
    self.isApplying = isApplying
    self.showResetConfirm = showResetConfirm
    self.isResetting = isResetting
    self.notice = notice
    self.privacyLevel = privacyLevel
    self.torForAllAvailable = torForAllAvailable
    self.isSwitchingRoute = isSwitchingRoute
    self.pendingLevel = pendingLevel
    self.showLowerOnMain = showLowerOnMain
    self.moveProgress = moveProgress
  }

  public var description: String {
    let lines = TorBridgeConfig(webtunnelLines: webtunnelLines).lineCount
    return "TorSettingsUiState(torState=\(torState), lines=\(lines), "
      + "linesInvalid=\(linesInvalid), isApplying=\(isApplying), "
      + "showResetConfirm=\(showResetConfirm), isResetting=\(isResetting), "
      + "notice=\(notice.map { "\($0)" } ?? "nil"), privacyLevel=\(privacyLevel), "
      + "torForAllAvailable=\(torForAllAvailable), isSwitchingRoute=\(isSwitchingRoute))"
  }
}

/// What the screen asks of the chats that move to mailboxes at the maximum level: its progress.
public struct Anonymity: Sendable {
  let observeProgress: @Sendable () -> AsyncStream<MailboxMigrationProgress>

  public init(progress: ObserveMailboxMigrationUseCase) {
    observeProgress = { progress() }
  }
}

/// Settings, Privacy, Privacy level: the level selector, Tor's status and, on the Advanced
/// screen, the bridge choice and Reset Tor.
///
/// Nyx connects to Tor directly and moves to a bridge by itself when Tor is blocked, so a person
/// has one bridge choice here: optional webtunnel lines, which Apply saves (Apply shows only while
/// the draft differs from the saved text). Opening the screen above the standard level starts Tor:
/// direct first is the policy, and the main account already runs Tor at these levels. A start from here is the screen's own hold:
/// leaving the screen releases it (`ReleaseTorUseCase`), which stops a Tor that nothing else needs
/// and leaves one that a whistle still asks for. At the standard level nothing runs over Tor, so
/// the screen starts nothing, shows no status and the choice is only saved; a change of level while
/// it is open starts Tor or ends the hold to match.
///
/// Apply and a confirmed Reset run past the screen, as Android runs them in the
/// application scope: the person asked for them, and leaving must not stop one half way. Every Tor
/// call goes through `torCalls`, one at a time, and the release is the last of them: a start that
/// had not run by then is skipped, and one that was running ends with a release of its own. The
/// draft of the bridge lines lives here and in no saved state, since it holds bridge addresses.
///
/// A move to maximum names the devices it unlinks on the sheet that asks, and asks for the PIN
/// before it does.
///
/// The privacy level is picked from a selector; the change runs past the screen for the same
/// reason as Apply, and the level itself is held by `SetPrivacyLevelUseCase`, not by the screen:
/// leaving the screen changes nothing.
///
/// Android reads the saved choice and starts in `init`. Here `onAppear()` does it, once, and
/// building the view model does nothing.
@MainActor
@Observable
public final class TorSettingsViewModel: BaseViewModel {
  public private(set) var state = TorSettingsUiState()

  private let observeState: ObserveTorStateUseCase
  private let observeRoute: ObserveTorRouteUseCase
  private let getBridges: GetTorBridgesUseCase
  private let applyBridges: ApplyTorBridgesUseCase
  private let startTor: StartTorUseCase
  private let releaseTor: ReleaseTorUseCase
  private let resetTor: ResetTorUseCase
  private let observePrivacyLevel: ObservePrivacyLevelUseCase
  private let isTorForAllAvailable: IsTorForAllAvailableUseCase
  private let setPrivacyLevel: SetPrivacyLevelUseCase
  private let anonymity: Anonymity?
  private let relink: any RelinkService

  /// The PIN prompt in front of a move that unlinks a device.
  @ObservationIgnored public let stepUp: PinStepUpPrompt

  @ObservationIgnored private let torCalls = AsyncLock()
  @ObservationIgnored private var hasAppeared = false
  /// The screen was left: nothing started from now on keeps Tor running.
  @ObservationIgnored private var left = false
  /// A start or an Apply asked Tor to run for the screen, and its hold is not released yet. Read
  /// and written with `torCalls` held.
  @ObservationIgnored private var holding = false
  /// The webtunnel lines as saved, which the switch applies with and the draft is compared to.
  @ObservationIgnored private var savedLines = ""
  /// This screen's own change of the level is running.
  @ObservationIgnored private var changingLevel = false
  /// A change of the level runs anywhere in the app, this screen's or not: the use case says so.
  @ObservationIgnored private var levelBusy = false

  public init(
    observeState: ObserveTorStateUseCase,
    observeRoute: ObserveTorRouteUseCase,
    getBridges: GetTorBridgesUseCase,
    applyBridges: ApplyTorBridgesUseCase,
    startTor: StartTorUseCase,
    releaseTor: ReleaseTorUseCase,
    resetTor: ResetTorUseCase,
    observePrivacyLevel: ObservePrivacyLevelUseCase,
    isTorForAllAvailable: IsTorForAllAvailableUseCase,
    setPrivacyLevel: SetPrivacyLevelUseCase,
    relink: any RelinkService,
    pinStepUp: PinStepUp,
    anonymity: Anonymity? = nil,
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.anonymity = anonymity
    self.relink = relink
    stepUp = pinStepUp.prompt()
    self.observeState = observeState
    self.observeRoute = observeRoute
    self.getBridges = getBridges
    self.applyBridges = applyBridges
    self.startTor = startTor
    self.releaseTor = releaseTor
    self.resetTor = resetTor
    self.observePrivacyLevel = observePrivacyLevel
    self.isTorForAllAvailable = isTorForAllAvailable
    self.setPrivacyLevel = setPrivacyLevel
    super.init(logCategory: .settings, globalErrorHandler: globalErrorHandler)
  }

  /// Shows the saved choice and Tor's status, and starts Tor for the screen when that is wanted.
  /// The first call does it; the screen's later appearances do nothing.
  public func onAppear() {
    guard !hasAppeared else { return }
    hasAppeared = true
    launchWithErrorHandling { [self] in
      for await torState in observeState() {
        state.torState = torState
      }
    }
    launchWithErrorHandling { [self] in
      for await route in observeRoute() {
        state.route = route
      }
    }
    state.torForAllAvailable = isTorForAllAvailable()
    launchWithErrorHandling { [self] in
      for await busy in setPrivacyLevel.switching() {
        levelBusy = busy
        state.isSwitchingRoute = changingLevel || levelBusy
      }
    }
    if let anonymity {
      launchWithErrorHandling { [self] in
        for await progress in anonymity.observeProgress() {
          state.moveProgress = progress
        }
      }
    }
    // A choice that cannot be read is not read as no bridge: nothing starts for it
    do {
      let saved = try getBridges()
      show(savedLines: saved.webtunnelLines)
    } catch is UnreadableTorBridgesError {
      log.warning("The saved bridge lines are not readable")
      state.hasSavedLines = true
      state.savedLinesUnreadable = true
    } catch {
      log.warning("The saved bridges were not read: \(errorTypeName(error))")
      state.notice = .failed
    }
    launchWithErrorHandling { [self] in
      for await level in observePrivacyLevel() {
        state.privacyLevel = level
        runTorCall { [self] in await matchHold(level) }
      }
    }
  }

  /// Makes the screen's hold on Tor fit the level: above standard it starts Tor, as opening always
  /// did; at standard nothing runs over Tor, so the hold ends. Called with `torCalls` held.
  private func matchHold(_ level: PrivacyLevel) async {
    guard level.torForAll else {
      await releaseHold()
      return
    }
    do {
      if !left && !holding {
        holding = true
        try await startTor()
      }
    } catch {
      log.warning("Tor could not be asked to start: \(errorTypeName(error))")
    }
    await releaseIfLeft()
  }

  /// The screen is left: its hold on Tor ends, after the call in flight. A later call ends its
  /// own (`releaseIfLeft()`).
  public override func onCleared() {
    left = true
    runTorCall { [self] in await releaseIfLeft() }
  }

  public func onLinesChanged(_ text: String) {
    state.webtunnelLines = text
    state.linesDirty = Self.trimmed(text) != Self.trimmed(savedLines)
    state.linesInvalid = false
    state.notice = nil
  }

  /// Saves the webtunnel lines of the field; a blank field removes them. Ignored while an earlier
  /// apply runs.
  public func onApplyClicked() {
    applyLines(state.webtunnelLines)
  }

  /// "Use Snowflake instead", offered when the saved bridges cannot be reached: removes the saved
  /// lines, and nothing removes them unless the person taps it.
  public func onUseSnowflakeClicked() {
    applyLines("")
  }

  private func applyLines(_ text: String) {
    guard !state.isApplying else { return }
    state.isApplying = true
    state.linesInvalid = false
    state.notice = nil
    let config = TorBridgeConfig(webtunnelLines: text)
    runTorCall { [self] in
      do {
        try await applyBridges(config)
        show(savedLines: text)
        state.notice = config.lineCount == 0 ? .linesRemoved : .linesSaved
      } catch is InvalidTorBridgesError {
        state.linesInvalid = true
      } catch {
        log.warning("The bridge choice was not applied: \(errorTypeName(error))")
        putBack()
        state.notice = .failed
      }
      state.isApplying = false
      await releaseIfLeft()
    }
  }

  /// After a failed apply the screen shows what the store holds: the save comes before the
  /// reroute, so a failure of the reroute leaves the new lines saved.
  private func putBack() {
    guard let saved = try? getBridges() else { return }
    // The draft stays: only what is saved is read back
    savedLines = saved.webtunnelLines
    state.hasSavedLines = !Self.trimmed(savedLines).isEmpty
    state.linesDirty = Self.trimmed(state.webtunnelLines) != Self.trimmed(savedLines)
  }

  /// `text` is the saved text now, and the draft.
  private func show(savedLines text: String) {
    savedLines = text
    state.webtunnelLines = text
    state.linesDirty = false
    state.hasSavedLines = !Self.trimmed(text).isEmpty
    state.savedLinesUnreadable = false
  }

  private static func trimmed(_ text: String) -> String {
    text.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// A level of the selector was pressed. A move into or out of maximum asks first; the others
  /// change at once.
  public func onPrivacyLevelSelected(_ level: PrivacyLevel) {
    guard !state.isSwitchingRoute, level != state.privacyLevel else { return }
    guard !level.torForAll || state.torForAllAvailable else { return }
    if level.maxAnonymity || state.privacyLevel.maxAnonymity {
      askToConfirm(level)
      return
    }
    applyLevel(level)
  }

  /// The sheet that asks before a move into or out of maximum; a linked device that may not go
  /// that low is told why instead.
  private func askToConfirm(_ level: PrivacyLevel) {
    state.notice = nil
    // A raise is never below anybody
    if level > state.privacyLevel {
      askToRaise(level)
      return
    }
    Task { [self] in
      do {
        if try await setPrivacyLevel.isBelowMain(level) {
          state.showLowerOnMain = true
        } else {
          state.pendingLevel = level
        }
      } catch {
        log.warning("The level of the main device was not read: \(errorTypeName(error))")
        state.notice = .failed
      }
    }
  }

  /// The sheet of a raise names what it unlinks, so it waits until that is read.
  private func askToRaise(_ level: PrivacyLevel) {
    Task { [self] in
      do {
        state.relink = try await relink.need()
        state.pendingLevel = level
      } catch {
        log.warning("The linked devices were not read: \(errorTypeName(error))")
        state.notice = .failed
      }
    }
  }

  public func onLowerOnMainDismissed() {
    state.showLowerOnMain = false
  }

  public func onLevelDismissed() {
    state.pendingLevel = nil
  }

  public func onLevelConfirmed() {
    guard let level = state.pendingLevel else { return }
    let unlinking = level.maxAnonymity ? state.relink.devices.map(\.id) : []
    if unlinking.isEmpty {
      confirmed(level)
    } else {
      // Closing the prompt leaves the sheet as it was, and nothing changed
      stepUp.require { [self] in
        guard state.pendingLevel == level else { return }
        confirmed(level, unlinking: unlinking)
      }
    }
  }

  private func confirmed(_ level: PrivacyLevel, unlinking: [String] = []) {
    state.pendingLevel = nil
    guard !state.isSwitchingRoute, level != state.privacyLevel else { return }
    applyLevel(level, unlinking: unlinking)
  }

  /// The change runs past the screen, so leaving it does not cut it short.
  private func applyLevel(_ level: PrivacyLevel, unlinking: [String] = []) {
    changingLevel = true
    state.isSwitchingRoute = true
    state.notice = nil
    Task { [self] in
      let result = await setPrivacyLevel(level, unlinking: unlinking)
      state.notice =
        switch result {
        case .applied, .belowMain: nil
        case .notSaved: .routeNotSaved
        case .notChanged: .routeNotChanged
        case .failed: .failed
        }
      state.showLowerOnMain = result == .belowMain
      changingLevel = false
      state.isSwitchingRoute = levelBusy
    }
  }

  public func onResetClicked() {
    state.showResetConfirm = true
  }

  public func onResetDismissed() {
    state.showResetConfirm = false
  }

  /// Deletes Tor's saved state, once the person has confirmed. Ignored while an earlier Reset runs.
  public func onResetConfirmed() {
    guard !state.isResetting else { return }
    state.showResetConfirm = false
    state.isResetting = true
    state.notice = nil
    runTorCall { [self] in
      await resetTor()
      state.notice = .reset
      state.isResetting = false
    }
  }

  /// Ends the screen's hold on Tor once the screen is gone and something asked for one; a no-op
  /// while it is on show. Called with `torCalls` held.
  private func releaseIfLeft() async {
    if left { await releaseHold() }
  }

  /// Ends the screen's hold on Tor, if it has one. Called with `torCalls` held.
  private func releaseHold() async {
    guard holding else { return }
    holding = false
    await releaseTor()
  }

  /// Runs `body` as one of the screen's Tor calls: one at a time, in the order asked, and to its
  /// end whether or not the screen is left.
  private func runTorCall(_ body: @escaping @MainActor () async -> Void) {
    Task { [torCalls] in
      try? await torCalls.withLock { await body() }
    }
  }
}
