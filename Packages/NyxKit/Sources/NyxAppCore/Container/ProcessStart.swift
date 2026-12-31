import FeatureLock
import Foundation
@preconcurrency import Navia
import NyxAttachments
import NyxData
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxShareCore
import UIKit
import os

extension AppContainer {
  /// What the process does as it starts, before any screen: nyx-android's `NyxChat.onCreate` and
  /// the parts of `MainActivity` that run for every launch. None of it derives a key, opens Navia
  /// or opens the database (`KeyFreeProcessStartTests`).
  ///
  /// - The saved language is picked, so the first screen speaks it; a start that could not read it
  ///   tries again at the first return to the foreground.
  /// - The choices a start on a locked phone could not read are read again (`rereadAfterUnlock()`),
  ///   and the integrity check runs once more if the accepted findings were among them.
  /// - The app lock starts following the lifecycle, then the socket's liveness monitor: both
  ///   observe the same lifecycle, whose observers run in the order they were added, so the app
  ///   lock decides first whether a return to the foreground locks the session.
  /// - Each return to the foreground makes a new message's notification alert again, even with
  ///   the one before it still in Notification Centre: `MainActivity.onStart`'s `forgetAlerts()`.
  /// - What a crash, a kill or a dead battery left in the attachments' `tmp/`, in the export
  ///   directory and among the copies of the attach sheet's picks goes, and so does a share the
  ///   extension staged that lapsed.
  /// - The device's integrity is checked, and the certificate pins are checked in debug builds.
  /// - The diagnostic log starts, navia's panic hook records where navia panics, and MetricKit's
  ///   reports of earlier crashes go into the log (`Diag`).
  /// - The socket's initializer starts following the session, which connects once it opens.
  /// - The history a linked device is still owed starts following the session too.
  ///
  /// Called once, by the app delegate as the launch finishes.
  @MainActor
  public func startProcess() {
    let localePending = OSAllocatedUnfairLock(initialState: !initializeLocale())
    observePresence()
    appLockObserver.start(lifecycle: platform.appLockLifecycle)
    webSocketLivenessMonitor.start()
    let notifier = incomingNotifier
    platform.processLifecycle.observe { [self] inForeground in
      guard inForeground else { return }
      notifier.forgetAlerts()
      // A start in the background of a locked phone cannot read the saved language: the first
      // return to the foreground, with the phone open, tries again
      if localePending.withLock({ $0 }) && initializeLocale() {
        localePending.withLock { $0 = false }
      }
      rereadAfterUnlock()
    }
    platform.protectedData.observe { [self] isAvailable in
      if isAvailable { rereadAfterUnlock() }
    }
    emptyLeftoversAtStart()
    let security = securityManager
    let log = NyxLog(.app)
    Task.detached {
      do {
        try await security.initialize()
      } catch {
        log.error("Security checks not run at start: \(errorTypeName(error))")
      }
    }
    if NyxLog.isDebugBuild {
      _ = CertificatePinningValidator().validatePinConfiguration()
    }
    startDiagnostics()
    webSocketInitializer.start()
    followAccountLevel()
    owedHistory.start()
  }

  /// Finishes, as each session starts, what a change of the account's level left undone
  /// (`AccountLevelCatchUp`). It reads nothing until the PIN has opened a session.
  func followAccountLevel() {
    let authentication = authenticationStateManager
    Task { [self] in
      for await open in authentication.observeIsAuthenticated() where open {
        await session().accountLevelCatchUp.run()
      }
    }
  }

  /// Reads the choices that a launch on a locked phone left at their fallbacks. Each store takes the
  /// stored value once it can, tells the screens that follow it, and does nothing after that. The
  /// wake refresh is asked for again, since a launch before the first unlock knew of no mailbox. A
  /// suspended process hears of an unlock only as it runs again, so the foreground asks too.
  ///
  /// A warning that could not read what was accepted shows everything found, and only a new check
  /// takes it back. It runs for a refused read alone: at every return it would bring a dismissed
  /// warning back.
  func rereadAfterUnlock() {
    _ = themeModeStore.mode
    _ = screenSecurityStore.isEnabled
    _ = mediatorRouteStore.privacyLevel
    _ = accountSupersededRepository.isSuperseded
    if securityPreferences.takeRefusedRead() { recheckIntegrity() }
    scheduleWakeRefresh()
  }

  /// One more integrity check, forced, on a task of its own that nothing waits for. A failure is
  /// not logged: the erase runs this too, and leaves no sign of itself.
  func recheckIntegrity() {
    let manager = securityManager
    Task.detached { _ = try? await manager.performSecurityChecks(force: true) }
  }

  @MainActor
  private func startDiagnostics() {
    let log = diagLog
    Diag.install(log)
    log.start()
    diagInstallPanicHook()
    metricKitDiag.start()
    Diag.event(.appStart, (.cold, 1), (.locked, 1))
  }

  /// A look at the presence check's clocks: at each return to the foreground, before the app lock
  /// decides whether to lock, and at each change of the date, the time or the zone, so the wall
  /// clock is anchored again at once (a forward clock fix followed by a reboot then counts only the
  /// time that passed). A deadline found passed starts the erase.
  @MainActor
  func observePresence() {
    platform.processLifecycle.observe { [self] inForeground in
      // The lifecycle reports on the main thread
      if inForeground { MainActor.assumeIsolated { lookAtPresence() } }
    }
    let names: [Notification.Name] = [
      .NSSystemClockDidChange, .NSSystemTimeZoneDidChange,
      UIApplication.significantTimeChangeNotification,
    ]
    for name in names {
      NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
        [self] _ in
        MainActor.assumeIsolated { lookAtPresence() }
      }
    }
  }

  /// One look at the presence check; when the deadline has passed, the erase runs on a task of its
  /// own and every later look returns at once.
  @MainActor
  func lookAtPresence() {
    let check = presenceCheck
    if check.check() == .erase {
      Task { await check.erase() }
    }
  }

  /// Picks the language the user chose, if any: `NyxChat.initializeLocale`. False when the saved
  /// language could not be read.
  func initializeLocale() -> Bool {
    do {
      if let code = try securePreferences.getLanguageCode() {
        localeManager.setAppLocale(code)
      }
      return true
    } catch {
      NyxLog(.app).error("Locale not initialized: \(errorTypeName(error))")
      return false
    }
  }

  /// Empties the attachments' `tmp/`, the export directory and the copies of the attach sheet's
  /// picks of what an earlier process left. None reads a row or a key.
  func emptyLeftoversAtStart() {
    let files = attachmentFileStore
    let picks = pickedFiles
    let inbox = shareInbox
    ExportDirectory.emptyAtStart()
    startCleanup.set(
      Task.detached {
        await files.emptyTmpAtStart()
        picks.empty()
        // What the share extension staged and nobody took in time
        inbox?.purgeExpired()
      })
  }
}
