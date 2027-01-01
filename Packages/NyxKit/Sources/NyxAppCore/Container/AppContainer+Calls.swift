import Foundation
import Network
import NyxCall
import NyxCallCore
import NyxData
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxNetwork
import NyxPay
import NyxPersistence
import NyxPush
import NyxPushCore
import NyxTor
import NyxWake
import UIKit
import notify
import os

/// Calls (`docs/protocols/calls.md`): the controller over the mediator's control plane and the call
/// lane, the CallKit surface, PushKit rings, and the facade the screens use.
extension AppContainer {
  /// How far back the cancelled rings in the push state still count, for a cancel that arrived
  /// while the app was not running.
  private static let cancelledRingLookbackMs: Int64 = 60_000

  /// The one use case that changes the privacy level: its lock serializes every change, so it is
  /// shared by every screen that asks for one.
  public var setPrivacyLevel: SetPrivacyLevelUseCase {
    single {
      let useCase = SetPrivacyLevelUseCase(routes: mediatorRouteRepository, push: pushRegistrar)
      useCase.setSyncRecorder(SessionSyncRecorder { [unowned self] in session().syncOutbox })
      useCase.setRelink { [unowned self] in session().relinkAtMaximum }
      useCase.setRole { [unowned self] in
        let session = session()
        if try await session.deviceDirectory.isMain() { return .main }
        let index = try await session.deviceStore.mainLevel()
        return .linked(
          mainLevel: PrivacyLevel.allCases.indices.contains(index ?? -1)
            ? index.map { PrivacyLevel.allCases[$0] } : nil)
      }
      return useCase
    }
  }

  /// The first choice of a level, which onboarding asks for before the account goes to the network.
  public var chooseInitialPrivacyLevel: ChooseInitialPrivacyLevelUseCase {
    single {
      ChooseInitialPrivacyLevelUseCase(routes: mediatorRouteRepository, push: pushRegistrar)
    }
  }

  var callPathMonitor: NWPathMonitor { single { NWPathMonitor() } }

  var callKitSystem: CallKitSystem {
    single { CallKitSystem(openingRingName: { L10n.string(.callIncomingCameraOff) }) }
  }

  /// Whether the Answer to a ring reported now needs the app in front: the session is locked, or
  /// this process has not opened it yet.
  private var ringOpensApp: @Sendable () -> Bool {
    { [unowned self] in CallKitSystem.lockedRingOpensApp && !appLockObserver.isSessionUsable }
  }

  var callSignaling: MediatorCallSignaling {
    single {
      MediatorCallSignaling(
        client: mediatorControlClient, packer: naviaManager,
        ringAuthority: DeviceRingAuthority(
          navia: naviaManager, directory: { [unowned self] in session().deviceDirectory },
          store: { [unowned self] in session().deviceStore }),
        firstWriteHeld: { [unowned self] in await session().firstWriteWait.holds($0) },
        introduced: { [unowned self] peer in
          let introductions = session().introductions
          let known = try? await introductions.isKnown(ourDid: peer.wireDid, peerDid: peer.peerDid)
          if known == true { return true }
          return await introductions.ensure(
            from: peer.wireDid, peer.conversationID, wait: Introductions.callWait)
        },
        funding: SessionPayFunding(funder: { [unowned self] in session().pay.funder }),
        isPayEnforced: { [unowned self] in session().pay.engine.isEnforced },
        isMailbox: { [unowned self] in try await accountLinks.carries($0) },
        mailboxControl: mailboxLinks, mailboxPacker: naviaManager,
        bringUpMailbox: { [unowned self] in
          await mailboxLinks.awaitUp($0, timeout: AppConstants.Mailbox.bringUpTimeout)
        },
        devices: callDevices)
    }
  }

  /// The bridge choice is the copy the closed app starts Tor with: the saved one is not readable on
  /// a locked phone.
  var ringTorWarmup: RingTorWarmup {
    single {
      RingTorWarmup(
        tor: torController, bridges: { [store = wakeTagStore] in try store.bridges() },
        isTor: { [store = mediatorRouteStore] in store.isTor })
    }
  }

  private var callDevices: SessionCallDevices {
    SessionCallDevices(
      directory: { [unowned self] in session().deviceDirectory },
      allows: { [unowned self] in await session().linkedCallRule.allows($0) })
  }

  var callController: CallController {
    single {
      let controller = CallController(
        signaling: callSignaling, engines: WebRtcMediaEngineFactory(), system: callKitSystem,
        store: SessionCallStoreAdapter(
          store: { [unowned self] in session().callStore }, devices: callDevices),
        environment: AppCallEnvironment(
          unlocked: { [unowned self] in authenticationStateManager.observeIsUnlocked() },
          connect: { [unowned self] in try? await webSocketRepository.connect() },
          routeWanted: { [unowned self] in await ringTorWarmup.want($0) },
          groupRingsMissed: { [unowned self] in await groupRings.missRinging() },
          missedTitle: { L10n.string(.callLogMissed) },
          incomingTitle: { L10n.string(.notificationIncomingCall) },
          confirmTitle: { L10n.string(.callConfirmNeeded) },
          clock: { SystemClock().currentTimeMillis },
          ringEnded: { [unowned self] in pushWakeHandler.ringFinished($0) },
          tellTurnedDown: { [unowned self] word, conversationId, ourDid, ageMs in
            await tellCallHandled(
              word, conversationId: conversationId, ourDid: ourDid, ageMs: ageMs)
          },
          postMissed: { [notifier = incomingNotifier] in
            notifier.postMissed(.missedCall, callID: $0, post: $1)
          },
          clearMissed: { [notifier = incomingNotifier] in
            notifier.withdrawMissed(.missedCall, callID: $0)
          }),
        clock: ContinuousCallClock(),
        rang: { [unowned self] callID, peer, ageMs in
          await session().callerListRelease.offered(
            conversationId: peer.conversationID,
            caller: callSignaling.callingDevice(callID) ?? peer.peerDid, ageMs: ageMs)
        },
        isAppActive: { await MainActor.run { UIApplication.shared.applicationState == .active } },
        answerNeedsApp: ringOpensApp,
        isMailbox: { [unowned self] in try await accountLinks.carries($0) },
        holdLink: { [unowned self] did, held in
          if held {
            // Only a mailbox gets a link of its own; a main or whistle DID never dials as one
            guard (try? await mailboxLinks.carries(did)) == true else { return }
            mailboxLinks.holdForCall(did)
          } else {
            mailboxLinks.releaseForCall(did)
          }
        },
        leavesTor: { [unowned self] in mediatorRouteRepository.isTorForAll },
        isLocked: isAppLocked)
      Task { await controller.bind() }
      NotificationCenter.default.addObserver(
        forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
      ) { _ in
        // The report to CallKit must finish before the process suspends.
        let task = BackgroundTask()
        MainActor.assumeIsolated { task.begin(named: "call-report") }
        Task {
          await controller.appDidEnterBackground()
          await MainActor.run { task.end() }
        }
      }
      NotificationCenter.default.addObserver(
        forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
      ) { _ in Task { await controller.handle(.appInFront) } }
      return controller
    }
  }

  /// The microphone of the calls, one-to-one and in groups.
  @MainActor var callMicrophone: CallMicrophone {
    single {
      CallMicrophone(
        permission: microphonePermission,
        isAppActive: { UIApplication.shared.applicationState == .active },
        restartCapture: { [unowned self] in
          await callController.restartAudio()
          await groupCallManager.restartMicrophone()
        })
    }
  }

  /// The facade of the screens, which also resolves the peer of a call-lane message.
  public var callsService: CallsService {
    single {
      CallsService(
        controller: callController, signaling: callSignaling,
        store: { [unowned self] in session().callStore }, devices: callDevices,
        torForAll: { [unowned self] in mediatorRouteRepository.torForAll() },
        chats: { [unowned self] in session().chatSetups },
        isMailbox: { [unowned self] id in
          (try? await session().mailboxRepository.mailboxDid(conversationId: id)) != nil
        },
        pinMailbox: { [unowned self] id, open in
          guard let did = try? await session().mailboxRepository.mailboxDid(conversationId: id)
          else { return }
          if open {
            mailboxDialMarks.openChat(did, links: mailboxLinks)
            await mailboxScheduler.pin(did)
          } else {
            mailboxDialMarks.closeChat(did, links: mailboxLinks)
            await mailboxScheduler.pin(nil)
          }
        },
        rootOf: { [unowned self] in (try? await session().deviceDirectory.rootOf($0)) ?? $0 },
        microphone: { [unowned self] in await callMicrophone.allows() })
    }
  }

  var ringNotices: RingNotices {
    single {
      RingNotices(
        center: platform.notificationCenter, notifier: incomingNotifier,
        ports: RingNotices.Ports(
          isRinging: { [unowned self] in
            let state = await callController.state
            let rings = [.pendingUnlock, .unlocking, .fetching, .ringing].contains(state.phase)
            if state.direction == .incoming, rings { return true }
            return await groupRings.isEngaged
          },
          isOpened: { [visibility = platform.visibility, unowned self] in
            visibility.isVisible() && authenticationStateManager.isAuthenticated
          },
          queueSteps: { [socket = webSocketManager] in socket.idleQueueSteps },
          isAllRead: { [unowned self] in
            (try? await session().conversationStore.getUnreadTotal()) == 0
          },
          inBackgroundTime: { await withBackgroundTime(named: "nyx-ring-notice", $0) }))
    }
  }

  var ringPushHandler: RingPushHandler {
    RingPushHandler(
      reporter: CallKitRingReporter(system: callKitSystem), opensApp: ringOpensApp,
      verdict: { [unowned self] in pushWakeHandler.ringVerdict($0) },
      onRing: { [unowned self] in await pushRang(uuid: $0, ageMs: $1, id: $2, opensApp: $3) })
  }

  /// The PushKit registry; it must exist from launch for a woken process to receive its push.
  var voipPushRegistry: VoipPushRegistry {
    single {
      return VoipPushRegistry(
        handler: ringPushHandler,
        allowed: mediatorRouteStore.knownPushAllowed,
        onToken: { [unowned self] token in
          Task { await pushRegistrar.setVoipToken(token) }
        })
    }
  }

  /// A VoIP push `id`, `ageMs` old, whose call the system shows as `uuid`, with `opensApp` as one
  /// that opens the app. Returns whether the call rings; one that does not is the caller's to end.
  func pushRang(uuid: UUID, ageMs: Int64?, id: String?, opensApp: Bool = false) async -> Bool {
    // Its Answer would end the joined call
    if await isInGroupCall() { return false }
    // A resume past the deadline locks before the ring reads the session.
    _ = appLockObserver.checkLockDeadline()
    // A cancel the extension recorded for a ring that is on comes before this push, which would
    // otherwise join a ring whose caller gave up
    await endCancelledRings()
    let rings = await callController.ringWake(
      uuid: uuid, pushAgeMs: ageMs, id: id, opensApp: opensApp)
    if rings { Task { await ringNotices.ringStarted() } }
    // A cancel may have landed between the verdict and the ring
    await endCancelledRings()
    if rings { watchCancelledRings() }
    return rings
  }

  /// Hands the call engine every ring the extension recorded as cancelled.
  private func endCancelledRings() async {
    let controller = callController
    for id in pushWakeHandler.cancelledRings(withinMs: Self.cancelledRingLookbackMs) {
      await controller.handle(.ringCancelled(id: id))
    }
  }

  /// The wait between two reads of the cancelled rings.
  var cancelledRingPause: @Sendable () async -> Void {
    single { () -> @Sendable () async -> Void in
      { try? await Task.sleep(for: .seconds(1)) }
    }
  }

  /// Reads the cancelled rings once a second until the pushed ring has its offer or is over, in
  /// case the Darwin notification of the extension did not reach this process. The fetch is part
  /// of that: a lock can take the ring from it back to the PIN.
  private func watchCancelledRings() {
    let pause = cancelledRingPause
    Task { [self] in
      repeat {
        await pause()
        await endCancelledRings()
      } while await callController.ringsGenerically()
    }
  }

  /// Held while a call is answered or on, from the Answer on: a session that opens behind a
  /// locked phone closes only once it is let go.
  var answeredCallHold: BackupWorkHold { single { BackupWorkHold() } }

  /// Takes `answeredCallHold` while a call, or the answered ring of a group call, needs the keys.
  private func followAnsweredCalls(_ controller: CallController) {
    holdAnsweredCalls({ await controller.observeState() }, while: \.needsSessionKeys)
    holdAnsweredCalls(
      { [answer = groupCallAnswer] in await answer.observe() }, while: { $0 != nil })
  }

  /// One source's own acquisition of `answeredCallHold`, taken and given back as its values ask.
  private func holdAnsweredCalls<Value: Sendable>(
    _ values: @escaping @Sendable () async -> AsyncStream<Value>,
    while isNeeded: @escaping @Sendable (Value) -> Bool
  ) {
    let hold = answeredCallHold
    Task {
      var isHeld = false
      for await value in await values() where isNeeded(value) != isHeld {
        isHeld.toggle()
        if isHeld { hold.acquire() } else { hold.release() }
      }
    }
  }

  /// Whether nothing of a call is written from `did`, a DID of ours: one that may not write yet
  /// (`FirstWriteWait`), or one no call is taken from (`LinkedCallRule`). A call to it neither
  /// rings nor is noted here.
  func isCallHeld(at did: String) async -> Bool {
    if await session().firstWriteWait.holds(did) { return true }
    return !(await session().linkedCallRule.allows(did))
  }

  /// Starts everything calls need at launch: PushKit, the call lane and the follow of the
  /// session. Safe to call more than once.
  public func startCalls() {
    _ = single("startCalls") { () -> Bool in
      WebRtcMediaEngine.prepare()
      let controller = callController
      // It routes the system's events of a group ring, which a push can bring before any screen
      _ = groupCallManager
      let signaling = callSignaling
      let inbox = CallInbox(
        resolver: callsService, target: controller,
        firstWriteHeld: { [unowned self] in await isCallHeld(at: $0) },
        inGroupCall: { [unowned self] in await isInGroupCall() },
        routing: signaling,
        // The ring waits for its start; the lane goes on meanwhile
        groupRing: { [rings = groupRings] delivery in Task { await rings.received(delivery) } })
      webSocketManager.setCallHandler(
        { await inbox.receive($0) }, dropped: { await inbox.dropped($0) })
      let voip = voipPushRegistry
      // The extension cannot reach the call engine: it records a cancelled ring and posts a Darwin
      // notification, and a cancel that came while the process was away is read now.
      var cancelToken: Int32 = 0
      notify_register_dispatch(PushWakeHandler.ringCancelled, &cancelToken, .main) {
        [unowned self] _ in
        Task { await endCancelledRings() }
      }
      Task { await endCancelledRings() }
      Task { @MainActor [self] in
        for await allowed in mediatorRouteStore.observePushAllowed() {
          voip.setAllowed(allowed)
        }
      }
      // The session is usable for a call when the app is unlocked and the device is too: inside
      // the app lock's grace period a locked phone still shows only the generic ring. One stream
      // carries the changes, so two of them never reach the controller out of order.
      let (usableChanges, usableSink) = AsyncStream.makeStream(
        of: Bool.self, bufferingPolicy: .unbounded)
      let usable = OSAllocatedUnfairLock(
        initialState: (authenticated: false, locked: false, protected: true))
      let apply: @Sendable (Bool?, Bool?, Bool?) -> Void = {
        authenticated, locked, deviceUnlocked in
        usable.withLock { state in
          if let authenticated { state.authenticated = authenticated }
          if let locked { state.locked = locked }
          if let deviceUnlocked { state.protected = deviceUnlocked }
          usableSink.yield(state.authenticated && !state.locked && state.protected)
        }
      }
      Task {
        for await now in usableChanges { await controller.handle(.sessionUsable(now)) }
      }
      Task {
        @MainActor [
          protectedData = platform.protectedData, answer = groupCallAnswer, warmup = ringTorWarmup
        ] in
        apply(nil, nil, protectedData.isAvailable)
        protectedData.observe { isAvailable in
          apply(nil, nil, isAvailable)
          Task {
            if isAvailable { await warmup.phoneUnlocked() } else { await answer.phoneLocked() }
          }
        }
      }
      Task { [self] in
        for await authenticated in authenticationStateManager.observeIsAuthenticated() {
          apply(authenticated, nil, nil)
          if authenticated {
            followGroupCalls()
            // An erase stops PushKit, and the next account may choose the level of the one before
            await MainActor.run {
              mediatorRouteStore.decidePush()
              voip.setAllowed(mediatorRouteStore.knownPushAllowed)
            }
            await controller.loadSeen()
            try? await session().callStore.prune()
            await groupCallManager.expireCalls()
          }
        }
      }
      Task { [self] in
        for await locked in authenticationStateManager.observeIsLocked() { apply(nil, locked, nil) }
      }
      Task { [self] in
        var held = false
        for await wantsHold in await controller.observeHold() where wantsHold != held {
          held = wantsHold
          if wantsHold { backupWorkHold.acquire() } else { backupWorkHold.release() }
        }
      }
      followAnsweredCalls(controller)
      // A change of network under an active call restarts its ICE (`docs/protocols/calls.md`,
      // "Media")
      let monitor = callPathMonitor
      let path = OSAllocatedUnfairLock(initialState: [NWInterface.InterfaceType]?.none)
      monitor.pathUpdateHandler = { update in
        let interfaces = update.status == .satisfied ? update.availableInterfaces.map(\.type) : []
        let changed = path.withLock { last -> Bool in
          defer { last = interfaces }
          return last != nil && last != interfaces
        }
        if changed { Task { await controller.handle(.networkChanged) } }
      }
      monitor.start(queue: DispatchQueue(label: "chat.nyx.calls.path"))
      Task { [self] in
        for await connected in webSocketManager.observeIsConnected() where connected {
          await controller.handle(.socketAuthenticated)
          await controller.endInterruptedCalls()
        }
      }
      return true
    }
  }
}

/// `CallDevices` over the session's device directory, which exists only once the session does.
struct SessionCallDevices: CallDevices {
  let directory: @Sendable () -> DeviceDirectory
  /// `LinkedCallRule.allows`.
  var allows: @Sendable (String) async -> Bool = { _ in true }

  /// `peer` with the DID this device speaks as in its chat, fixed from here on whatever moves
  /// while the call lasts. `address` is the DID a signal arrived at. Nil on a linked device with
  /// no DID of its own in the chat, when that cannot be read, and where no call is taken from that
  /// DID: nothing of a call then goes.
  func speaking(_ peer: CallPeer?, at address: String? = nil) async -> CallPeer? {
    guard var peer else { return nil }
    var wire = address
    if wire.map({ $0.utf8.elementsEqual(peer.ourDid.utf8) }) ?? true {
      wire = try? await directory().speakingDid(peer.ourDid)
    }
    guard let wire, await allows(wire) else { return nil }
    peer.deviceDid = wire.utf8.elementsEqual(peer.ourDid.utf8) ? nil : wire
    return peer
  }

  func ourDid(_ root: String) async -> String? {
    try? await directory().speakingDid(root)
  }

  func peerDids(_ root: String) async -> [String] {
    [root] + ((try? await directory().peerDevices(root)) ?? [])
  }

  func mayCall(from wireDid: String) async -> Bool { await allows(wireDid) }
}

/// `CallStore` over the session's database, which exists only once the session does.
struct SessionCallStoreAdapter: CallStore {
  let store: @Sendable () -> GRDBCallStore
  let devices: SessionCallDevices

  func file(_ entry: CallLogEntry) async throws { try await store().file(entry) }
  func observeLog() -> AsyncStream<[CallLogEntry]> { store().observeLog() }
  func log(conversationID: String) async throws -> [CallLogEntry] {
    try await store().log(conversationID: conversationID)
  }
  func markSeen(callID: String, ended: Bool) async throws {
    try await store().markSeen(callID: callID, ended: ended)
  }
  func seen() async throws -> [String: Bool] { try await store().seen() }
  func inProgress() async throws -> [CallLogEntry] { try await store().inProgress() }
  func callPeer(conversationID: String) async throws -> CallPeer? {
    await devices.speaking(try await store().callPeer(conversationID: conversationID))
  }
  func isMuted(conversationID: String) async -> Bool {
    await store().isMuted(conversationID: conversationID)
  }
  func prune() async throws { try await store().prune() }
}

/// Runs `work` on when the app goes behind meanwhile, in the time the system gives.
func withBackgroundTime(named name: String, _ work: () async -> Void) async {
  let task = await MainActor.run {
    let task = BackgroundTask()
    task.begin(named: name)
    return task
  }
  await work()
  await task.end()
}

/// A `UIApplication` background task, ended once: by the work or by the system's expiry.
@MainActor private final class BackgroundTask {
  private var id = UIBackgroundTaskIdentifier.invalid

  func begin(named name: String) {
    id = UIApplication.shared.beginBackgroundTask(withName: name) { [self] in end() }
  }

  func end() {
    guard id != .invalid else { return }
    UIApplication.shared.endBackgroundTask(id)
    id = .invalid
  }
}
