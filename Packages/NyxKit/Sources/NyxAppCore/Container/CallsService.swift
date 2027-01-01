import AVFoundation
import Foundation
import Network
import NyxCall
import NyxCallCore
import NyxCallProtocol
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxPersistence
import NyxProtocol
import NyxPush
import UIKit
import UserNotifications
import os

/// `CallsFacade` for the screens: the controller's commands, and the availability of a call
/// button (`docs/protocols/calls.md`, "On the device"). A conversation is callable when it is an
/// `ACTIVE` `DIRECT` one, its contact is not blocked, the mediator lists `call/2` and
/// `ice-servers/1`. At a level that uses Tor, and on a mailbox, the person first accepts that the
/// call's media shows their IP address to the call server.
public final class CallsService: CallsFacade, CallPeerResolver, @unchecked Sendable {
  private let controller: CallController
  private let signaling: MediatorCallSignaling
  private let store: @Sendable () -> GRDBCallStore
  private let devices: SessionCallDevices
  private let torForAll: @Sendable () -> AsyncStream<Bool>
  private let isMailbox: @Sendable (String) async -> Bool
  private let pinMailbox: @Sendable (_ conversationID: String, _ open: Bool) async -> Void
  private let rootOf: @Sendable (String) async -> String
  private let microphone: @Sendable () async -> Bool
  private let chats: @Sendable () -> any ChatSetupDirectory

  init(
    controller: CallController, signaling: MediatorCallSignaling,
    store: @escaping @Sendable () -> GRDBCallStore, devices: SessionCallDevices,
    torForAll: @escaping @Sendable () -> AsyncStream<Bool>,
    chats: @escaping @Sendable () -> any ChatSetupDirectory,
    isMailbox: @escaping @Sendable (String) async -> Bool = { _ in false },
    pinMailbox: @escaping @Sendable (String, Bool) async -> Void = { _, _ in },
    rootOf: @escaping @Sendable (String) async -> String = { $0 },
    microphone: @escaping @Sendable () async -> Bool = { true }
  ) {
    self.microphone = microphone
    self.rootOf = rootOf
    self.pinMailbox = pinMailbox
    self.isMailbox = isMailbox
    self.controller = controller
    self.signaling = signaling
    self.store = store
    self.devices = devices
    self.torForAll = torForAll
    self.chats = chats
  }

  // MARK: - CallPeerResolver

  /// A read that fails counts as blocked: a blocked contact's ring must stay quiet.
  public func isBlocked(from peerDid: String, to ourDid: String) async -> Bool {
    let peerRoot = await rootOf(peerDid)
    let ourRoot = await rootOf(ourDid)
    return (try? await store().isBlocked(from: peerRoot, to: ourRoot)) ?? true
  }

  /// A signal arrives between two devices; the call is the conversation's, between the two roots.
  /// A call that is live goes on after either end moved the chat to a new DID: its signals keep the
  /// DIDs it started with, which no chat names any more.
  public func peer(from peerDid: String, to ourDid: String) async -> CallPeer? {
    let peerRoot = await rootOf(peerDid)
    let ourRoot = await rootOf(ourDid)
    let found = try? await store().peer(from: peerRoot, to: ourRoot)
    if let peer = await devices.speaking(found, at: ourDid) { return peer }
    for await state in await controller.observeState() {
      // The DID it arrived at first: a root that moved under the call is no longer the call's
      return state.liveCall(from: peerRoot, to: ourDid)
        ?? state.liveCall(from: peerRoot, to: ourRoot)
    }
    return nil
  }

  // MARK: - Observing

  public func observeState() -> AsyncStream<CallState> {
    let (stream, continuation) = AsyncStream.makeStream(of: CallState.self)
    let task = Task {
      for await state in await controller.observeState() { continuation.yield(state) }
      continuation.finish()
    }
    continuation.onTermination = { _ in task.cancel() }
    return stream
  }

  public func observeCallable(conversationID: String) -> AsyncStream<CallAvailability> {
    let (stream, continuation) = AsyncStream.makeStream(of: CallAvailability.self)
    let task = Task { [self] in
      let ticks = AsyncStream<Void> { ticker in
        let sources: [Task<Void, Never>] = [
          Task {
            for await _ in await controller.observeState() { ticker.yield() }
          },
          Task {
            for await _ in torForAll() { ticker.yield() }
          },
          Task {
            for await _ in store().observeCallable(conversationID: conversationID) {
              ticker.yield()
            }
          },
          Task {
            for await _ in chats().observeNoCall() { ticker.yield() }
          },
        ]
        ticker.onTermination = { _ in
          for source in sources { source.cancel() }
        }
      }
      var last: CallAvailability?
      for await _ in ticks {
        let now = await availability(conversationID: conversationID)
        if now != last {
          last = now
          continuation.yield(now)
        }
      }
      continuation.finish()
    }
    continuation.onTermination = { _ in task.cancel() }
    return stream
  }

  public func setMailboxChatOpen(conversationID: String, open: Bool) async {
    await pinMailbox(conversationID, open)
  }

  public func isMailboxChat(conversationID: String) async -> Bool {
    await isMailbox(conversationID)
  }

  private func availability(conversationID: String) async -> CallAvailability {
    // A chat this linked device cannot write in yet takes no call
    if await chats().isNotReady(conversationID) { return .notOffered }
    var tor = false
    for await value in torForAll() {
      tor = value
      break
    }
    // A mailbox's features are those of its own link, which may not be up yet: its call is offered
    let mailbox = await isMailbox(conversationID)
    return Self.availability(
      isCallable: await callPeer(conversationID: conversationID) != nil,
      tor: tor, offered: signaling.isOffered || mailbox,
      busy: await controller.state.isNonTerminal, mailbox: mailbox)
  }

  /// Whom a call from `conversationID` rings, with the DID this device speaks as.
  private func callPeer(conversationID: String) async -> CallPeer? {
    await devices.speaking(try? await store().callPeer(conversationID: conversationID))
  }

  /// What a call button does, from the facts it depends on, in the order they matter.
  static func availability(
    isCallable: Bool, tor: Bool, offered: Bool, busy: Bool, mailbox: Bool = false
  ) -> CallAvailability {
    guard isCallable else { return .notOffered }
    if mailbox { return busy ? .busy : .ipWarning }
    guard offered else { return .notOffered }
    if busy { return .busy }
    return tor ? .ipWarning : .available
  }

  /// A row of a chat that takes no call yet is not one to call back from.
  public func observeLog() -> AsyncStream<[CallLogRow]> {
    Self.withoutCalls(store().observeLogRows(), in: chats().observeNoCall())
  }

  public func observeCallsHere(conversationID: String) -> AsyncStream<Bool> {
    let (stream, continuation) = AsyncStream.makeStream(
      of: Bool.self, bufferingPolicy: .bufferingNewest(1))
    let noCall = chats().observeNoCall()
    let task = Task {
      for await none in noCall { continuation.yield(!none.contains(conversationID)) }
      continuation.finish()
    }
    continuation.onTermination = { _ in task.cancel() }
    return stream
  }

  static func withoutCalls(
    _ log: AsyncStream<[CallLogRow]>, in notReady: AsyncStream<Set<String>>
  ) -> AsyncStream<[CallLogRow]> {
    let (stream, continuation) = AsyncStream.makeStream(
      of: [CallLogRow].self, bufferingPolicy: .bufferingNewest(1))
    let latest = OSAllocatedUnfairLock(
      initialState: (rows: [CallLogRow]?.none, notReady: Set<String>?.none))
    let publish: @Sendable ([CallLogRow]?, Set<String>?) -> Void = { rows, chats in
      latest.withLock { latest in
        if let rows { latest.rows = rows }
        if let chats { latest.notReady = chats }
        guard let rows = latest.rows, let notReady = latest.notReady else { return }
        continuation.yield(
          rows.map { row in
            guard row.isCallable, notReady.contains(row.entry.conversationID) else { return row }
            return CallLogRow(
              entry: row.entry, displayName: row.displayName, isCallable: false,
              picture: row.picture)
          })
      }
    }
    let task = Task {
      await withTaskGroup(of: Void.self) { group in
        group.addTask {
          for await rows in log { publish(rows, nil) }
        }
        group.addTask {
          var answered = false
          for await chats in notReady {
            answered = true
            publish(nil, chats)
          }
          // A directory with no answer leaves every row as it is
          if !answered { publish(nil, []) }
        }
      }
      continuation.finish()
    }
    continuation.onTermination = { _ in task.cancel() }
    return stream
  }

  public func observeConversationLog(conversationID: String) -> AsyncStream<[CallLogEntry]> {
    store().observeConversationLog(conversationID: conversationID)
  }

  public func deleteCalls(callIDs: [String]) async throws {
    try await store().delete(callIDs: callIDs)
  }

  public func deleteLog(conversationID: String) async throws {
    try await store().deleteLog(conversationID: conversationID)
  }

  public func clearLog() async throws { try await store().deleteVisible() }

  // MARK: - Commands

  public func start(conversationID: String, media: Set<CallMedia>, warned: Bool) async {
    guard await availability(conversationID: conversationID).buttonWorks,
      let peer = await callPeer(conversationID: conversationID),
      await microphone()
    else { return }
    // A refused camera places the call with audio only
    let media = await CallCameraAccess.allowing(media)
    await controller.handle(.start(peer: peer, media: media), warned: warned)
  }

  public func askBeforeAnswer(callID: String?, media: Set<CallMedia>) async -> Bool {
    await controller.askBeforeAnswer(callID: callID, media: media)
  }

  public func answerPending(callID: String) async {
    await controller.handle(.answerPending(callID: callID))
  }

  public func cancelQuestion() async { await controller.cancelQuestion() }

  public func confirmMailboxWarning(callID: String?) async {
    await controller.confirmMailboxWarning(callID: callID)
  }

  public func answer(media: Set<CallMedia>) async { await controller.handle(.accept(media: media)) }
  public func decline() async { await controller.handle(.decline) }
  public func pinEntered() async { await controller.handle(.pinSucceeded) }
  public func hangUp() async { await controller.handle(.hangUp) }

  public func endCall(withConversation conversationID: String) async {
    let state = await controller.state
    guard state.isNonTerminal, state.peer?.conversationID == conversationID else { return }
    await controller.handle(state.phase == .ringing ? .decline : .hangUp)
  }
  public func endAndAnswerWaiting(callID: String) async {
    await controller.handle(.endAndAnswerWaiting(callID: callID))
  }
  public func declineWaiting() async { await controller.handle(.declineWaiting) }

  public func setMuted(_ muted: Bool) async { await controller.setMuted(muted) }
  public func setCameraEnabled(_ enabled: Bool) async { await controller.setCameraEnabled(enabled) }
  public func flipCamera() async { await controller.flipCamera() }
  public func setSpeaker(_ on: Bool) async { CallAudioRoute.setSpeaker(on) }
}

/// The audio routes of a call, on the audio session CallKit activated. Device-only effects.
enum CallAudioRoute: Equatable {
  case earpiece
  case speaker
  case bluetooth
  case wired

  /// The route the audio plays on now.
  static var current: CallAudioRoute {
    switch AVAudioSession.sharedInstance().currentRoute.outputs.first?.portType {
    case .builtInSpeaker?: .speaker
    case .bluetoothA2DP?, .bluetoothHFP?, .bluetoothLE?: .bluetooth
    case .headphones?, .headsetMic?, .usbAudio?: .wired
    default: .earpiece
    }
  }

  /// The routes of the headsets that are connected: Bluetooth and wired.
  static var external: [CallAudioRoute] {
    let inputs = AVAudioSession.sharedInstance().availableInputs ?? []
    return [CallAudioRoute.bluetooth, .wired].filter { route in
      inputs.contains { route.ports.contains($0.portType) }
    }
  }

  static func setSpeaker(_ on: Bool) { (on ? speaker : earpiece).select() }

  func select() {
    let session = AVAudioSession.sharedInstance()
    switch self {
    case .speaker:
      try? session.setPreferredInput(session.availableInputs?.first { $0.portType == .builtInMic })
      CallAudioSession.apply(loudspeaker: true, to: session)
    case .earpiece:
      try? session.setPreferredInput(session.availableInputs?.first { $0.portType == .builtInMic })
      CallAudioSession.apply(loudspeaker: false, to: session)
    case .bluetooth, .wired:
      try? session.setPreferredInput(session.availableInputs?.first { ports.contains($0.portType) })
    }
  }

  private var ports: [AVAudioSession.Port] {
    switch self {
    case .bluetooth: [.bluetoothHFP, .bluetoothLE]
    case .wired: [.headsetMic, .usbAudio]
    default: []
    }
  }
}

/// What the controller needs of the app that is not a call: the PIN, the socket and the
/// notifications.
struct AppCallEnvironment: CallEnvironment {
  /// `AuthenticationStateManager.observeIsUnlocked()`: a lock that still holds its close back for
  /// a backup is a lock.
  let unlocked: @Sendable () -> AsyncStream<Bool>
  let connect: @Sendable () async -> Void
  let routeWanted: @Sendable (Bool) async -> Void
  let groupRingsMissed: @Sendable () async -> Void
  let missedTitle: @Sendable () -> String
  let incomingTitle: @Sendable () -> String
  let confirmTitle: @Sendable () -> String
  let clock: @Sendable () -> Int64
  let ringEnded: @Sendable (String) -> Void
  let tellTurnedDown: @Sendable (CallHandledBody, String, String, Int64) async -> Void
  /// Shows the missed-call notice of a call in its turn among the other notices.
  let postMissed:
    @Sendable (_ callID: String?, _ post: @escaping @Sendable () async -> Void) -> Void
  let clearMissed: @Sendable (_ callID: String) -> Void

  func turnedDown(callID: String, conversationID: String, ourDid: String, ageMs: Int64) async {
    await tellTurnedDown(
      CallHandledBody(callId: callID, how: .declined), conversationID, ourDid, ageMs)
  }

  func withdrawMissed(callID: String) async { clearMissed(callID) }

  func requestPin() async -> Bool {
    // The lock screen is the app's own: the answer brought the app forward, and the user
    // unlocks it as always. Waits for that, up to the ring's own timeout.
    await withTaskGroup(of: Bool.self) { group in
      group.addTask {
        for await value in unlocked() where value { return true }
        return false
      }
      group.addTask {
        try? await Task.sleep(for: .milliseconds(CallConstants.ringTimeoutMs))
        return false
      }
      let first = await group.next() ?? false
      group.cancelAll()
      return first
    }
  }

  func wantRoute(_ wanted: Bool) async { await routeWanted(wanted) }
  func missGroupRings() async { await groupRingsMissed() }
  func dialAndDrain() async { await connect() }
  func redial() async { await connect() }

  func notifyMissed(media: Set<CallMedia>, callID: String?) async {
    let title = missedTitle()
    postMissed(callID) {
      try? await UNUserNotificationCenter.current().add(Self.missedCall(titled: title))
    }
  }

  /// The notice of the kind a cancel wake posts too, so one takes the other's place and both lead
  /// to the Calls tab. Generic like a message notification: no name, whoever calls and whatever the
  /// lock state, as a hidden contact's name must not reach the lock screen.
  static func missedCall(titled title: String) -> UNNotificationRequest {
    let content = UNMutableNotificationContent()
    content.title = title
    content.threadIdentifier = SystemIncomingNotifier.threadIdentifier(for: .missedCall)
    content.userInfo = [
      SystemUserNotificationCenter.kindKey: NotificationKind.missedCall.rawValue
    ]
    return UNNotificationRequest(
      identifier: SystemIncomingNotifier.identifier(for: .missedCall), content: content,
      trigger: nil)
  }

  func showSilentIncoming(_ shown: Bool) async {
    let center = UNUserNotificationCenter.current()
    guard shown else {
      center.removeDeliveredNotifications(withIdentifiers: ["nyx.call.incoming"])
      return
    }
    // Generic and silent, like the missed-call one: no name, no sound, and the lock screen is not
    // woken past what Focus allows
    let content = UNMutableNotificationContent()
    content.title = incomingTitle()
    content.interruptionLevel = .passive
    let request = UNNotificationRequest(
      identifier: "nyx.call.incoming", content: content, trigger: nil)
    try? await center.add(request)
  }

  func showConfirmNeeded(_ shown: Bool) async {
    await CallConfirmNotice.show(shown, title: confirmTitle())
  }

  func ringFinished(id: String) async { ringEnded(id) }

  func wallClockMs() -> Int64 { clock() }
}
