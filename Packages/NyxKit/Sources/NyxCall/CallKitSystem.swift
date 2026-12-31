import AVFoundation
import CallKit
import Foundation
import NyxDomain
import NyxFoundation
import os

/// `CallSystem` over CallKit. The provider is generic: its name is "Nyx", every handle is the
/// same generic one, and the calls stay out of the system's Recents, so the lock screen, a watch
/// or a car shows nothing about who calls. The device-only part (a real answer from the lock
/// screen, the audio session activation) cannot be exercised without a signed build.
public final class CallKitSystem: NSObject, CallSystem, CXProviderDelegate, @unchecked Sendable {
  public let events: AsyncStream<CallSystemEvent>
  private let sink: AsyncStream<CallSystemEvent>.Continuation
  private let provider: CXProvider
  private let controller: CXCallController
  private let log = NyxLog(.app)
  /// The calls this device placed: CallKit marks only those connected by a report; an answered
  /// incoming call is connected by the answer.
  private let outgoing = OSAllocatedUnfairLock(initialState: Set<UUID>())
  /// The calls that start on the loudspeaker: video and group calls, which are held at arm's
  /// length. A one-to-one voice call starts on the earpiece.
  private let loudspeaker = OSAllocatedUnfairLock(initialState: Set<UUID>())
  /// Whether CallKit's audio session is active, so that only a call's route changes are logged.
  private let audioActive = OSAllocatedUnfairLock(initialState: false)
  private static let startAttempts = 10
  /// The switch of the rings that open the app (`reportIncomingOpeningApp`): off, each rings as a
  /// voice call that says "Nyx".
  public static let lockedRingOpensApp = true
  private let openingRingName: @Sendable () -> String
  private let watchMayBePaired: @Sendable () -> Bool
  private let outputs: @Sendable () -> [AVAudioSession.Port]
  private let nowMs: @Sendable () -> Int64
  private let calls: any PhoneCalls
  /// What this process knows of the calls it shows, for who ended one.
  private struct Rings {
    /// Every call this process reported or started, the ended ones too: none of them is another
    /// call.
    var own = Set<UUID>()
    /// The incoming calls still on: when each was reported, and whether another call has been seen
    /// since, which stays so.
    var ringing = [UUID: (atMs: Int64, otherCallSeen: Bool)]()

    mutating func seeOtherCall() {
      for uuid in ringing.keys { ringing[uuid]?.otherCallSeen = true }
    }
  }
  private let rings = OSAllocatedUnfairLock(initialState: Rings())

  public static func configuration() -> CXProviderConfiguration {
    let configuration = CXProviderConfiguration()
    configuration.maximumCallGroups = 1
    configuration.maximumCallsPerCallGroup = 1
    configuration.supportsVideo = true
    configuration.supportedHandleTypes = [.generic]
    configuration.includesCallsInRecents = false
    return configuration
  }

  public init(
    provider: CXProvider = CXProvider(configuration: configuration()),
    controller: CXCallController = CXCallController(),
    openingRingName: @escaping @Sendable () -> String = { "Nyx" },
    watchMayBePaired: @escaping @Sendable () -> Bool,
    outputs: @escaping @Sendable () -> [AVAudioSession.Port] = {
      AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType)
    },
    calls: (any PhoneCalls)? = nil,
    nowMs: @escaping @Sendable () -> Int64 = {
      Int64(clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1_000_000)
    }
  ) {
    self.openingRingName = openingRingName
    self.watchMayBePaired = watchMayBePaired
    self.outputs = outputs
    self.nowMs = nowMs
    self.provider = provider
    self.controller = controller
    self.calls = calls ?? ObservedCalls(controller.callObserver)
    (events, sink) = AsyncStream.makeStream(of: CallSystemEvent.self)
    super.init()
    provider.setDelegate(self, queue: nil)
    // From the start, so a call that comes and goes during a ring is heard of
    self.calls.observe { [weak self] call in self?.callChanged(call) }
    NotificationCenter.default.addObserver(
      self, selector: #selector(routeChanged(_:)), name: AVAudioSession.routeChangeNotification,
      object: nil)
  }

  /// What the system shows of a call: the generic handle, and `name`, which is "Nyx" or, for a
  /// group call, the "Group call" wording; never who calls or which group, as on Android.
  static func update(hasVideo: Bool, name: String = "Nyx") -> CXCallUpdate {
    let update = CXCallUpdate()
    update.remoteHandle = CXHandle(type: .generic, value: "Nyx")
    update.localizedCallerName = name
    update.hasVideo = hasVideo
    update.supportsHolding = false
    update.supportsGrouping = false
    update.supportsUngrouping = false
    update.supportsDTMF = false
    return update
  }

  public func reportIncoming(uuid: UUID, hasVideo: Bool) async throws {
    try await reportIncoming(uuid: uuid, update: Self.update(hasVideo: hasVideo))
    if hasVideo { routeToLoudspeaker(uuid) }
  }

  /// The system unlocks the phone and opens the app after the Answer of a video call only. It
  /// starts no camera, which the wording says.
  private var openingUpdate: CXCallUpdate { Self.update(hasVideo: true, name: openingRingName()) }

  public func reportIncomingOpeningApp(uuid: UUID) async throws {
    try await reportIncoming(uuid: uuid, update: openingUpdate)
  }

  public func reportIncomingRead(uuid: UUID, hasVideo: Bool) async {
    if hasVideo { return await reportIncomingVideo(uuid: uuid) }
    provider.reportCall(with: uuid, updated: Self.update(hasVideo: false))
  }

  /// The ring of a group call, named `name`; it joins on the loudspeaker like every group call.
  public func reportGroupRing(uuid: UUID, hasVideo: Bool, name: String) async throws {
    try await reportIncoming(uuid: uuid, update: Self.update(hasVideo: hasVideo, name: name))
    routeToLoudspeaker(uuid)
  }

  /// A call PushKit reported before anything was known that turned out to be a group call's ring:
  /// it goes on as `name`, on the loudspeaker, whether it still rings or was answered meanwhile.
  /// One that is over changes nothing: the next call starts on its own route.
  public func reportGroupRing(uuid: UUID, updatedTo name: String, hasVideo: Bool) {
    guard isOn(uuid: uuid) else { return }
    routeToLoudspeaker(uuid)
    provider.reportCall(with: uuid, updated: Self.update(hasVideo: hasVideo, name: name))
    configureAudioSession()
  }

  /// The calls on the phone that are not Nyx's own.
  private func otherCalls() -> [UUID] {
    let on = calls.current.filter { !$0.hasEnded }.map(\.uuid)
    return rings.withLock { rings in on.filter { !rings.own.contains($0) } }
  }

  private func callChanged(_ call: PhoneCall) {
    // Ended or not: it was there during the ring
    rings.withLock { rings in
      if !rings.own.contains(call.uuid) { rings.seeOtherCall() }
    }
  }

  private func lookForOtherCalls() {
    guard !otherCalls().isEmpty else { return }
    rings.withLock { $0.seeOtherCall() }
  }

  /// Returns whether `uuid` rings from here: a UUID reported twice keeps its first ring.
  private func noteReported(_ uuid: UUID) -> Bool {
    let now = nowMs()
    let isNew = rings.withLock { rings in
      rings.own.insert(uuid)
      guard rings.ringing[uuid] == nil else { return false }
      rings.ringing[uuid] = (now, false)
      return true
    }
    lookForOtherCalls()
    return isNew
  }

  /// The system has answered the report of `uuid`. A refused one rang nothing, and another call
  /// may be listed only now.
  private func noteAnswered(_ uuid: UUID, taken: Bool, isNew: Bool) {
    if taken { return lookForOtherCalls() }
    if isNew { rings.withLock { _ = $0.ringing.removeValue(forKey: uuid) } }
  }

  /// Who ended the call `uuid`, as far as this phone can tell.
  private func endSource(of uuid: UUID) -> CallSystemEndSource {
    lookForOtherCalls()
    let ring = rings.withLock { $0.ringing.removeValue(forKey: uuid) }
    return CallEndFacts(
      otherCallSeen: ring?.otherCallSeen ?? !otherCalls().isEmpty,
      ringAgeMs: ring.map { nowMs() - $0.atMs }, outputs: outputs(),
      watchMayBePaired: watchMayBePaired()
    ).source
  }

  private func reportIncoming(uuid: UUID, update: CXCallUpdate) async throws {
    let isNew = noteReported(uuid)
    do {
      try await provider.reportNewIncomingCall(with: uuid, update: update)
      noteAnswered(uuid, taken: true, isNew: isNew)
    } catch let error as CXErrorCodeIncomingCallError {
      noteAnswered(uuid, taken: false, isNew: isNew)
      switch error.code {
      case .filteredByDoNotDisturb, .filteredByBlockList: throw CallSystemReportError.filtered
      case .callUUIDAlreadyExists: throw CallSystemReportError.alreadyReported
      default: throw error
      }
    }
  }

  /// The offer of a call that rang as voice, such as a PushKit wake, turned out to carry video:
  /// the call rings as a video call and starts on the loudspeaker.
  public func reportIncomingVideo(uuid: UUID) async {
    routeToLoudspeaker(uuid)
    provider.reportCall(with: uuid, updated: Self.update(hasVideo: true))
    configureAudioSession()
  }

  public func reportOutgoingStarted(uuid: UUID, hasVideo: Bool) async {
    await reportOutgoingStarted(uuid: uuid, hasVideo: hasVideo, onLoudspeaker: hasVideo)
  }

  /// A group call, named `name`: always on the loudspeaker, with or without video.
  public func reportGroupStarted(uuid: UUID, hasVideo: Bool, name: String) async {
    await reportOutgoingStarted(uuid: uuid, hasVideo: hasVideo, onLoudspeaker: true)
    provider.reportCall(with: uuid, updated: Self.update(hasVideo: hasVideo, name: name))
  }

  private func reportOutgoingStarted(uuid: UUID, hasVideo: Bool, onLoudspeaker: Bool) async {
    let handle = CXHandle(type: .generic, value: "Nyx")
    let action = CXStartCallAction(call: uuid, handle: handle)
    action.isVideo = hasVideo
    outgoing.withLock { _ = $0.insert(uuid) }
    rings.withLock { _ = $0.own.insert(uuid) }
    if onLoudspeaker { routeToLoudspeaker(uuid) }
    // The system may still be closing the call this one takes the place of
    for attempt in 1...Self.startAttempts {
      do {
        return try await controller.request(CXTransaction(action: action))
      } catch let error as CXErrorCodeRequestTransactionError
        where error.code == .maximumCallGroupsReached && attempt < Self.startAttempts
      {
        try? await Task.sleep(for: .milliseconds(100))
      } catch {
        log.warning(
          "Outgoing call not started on the system: \(errorTypeName(error)) \((error as NSError).code)"
        )
        return
      }
    }
  }

  func routeToLoudspeaker(_ uuid: UUID) {
    loudspeaker.withLock { _ = $0.insert(uuid) }
    CallAudioSession.choose(loudspeaker: true)
  }

  /// The call is over: the next one starts on the earpiece unless it is routed otherwise.
  private func forgetLoudspeaker(_ uuid: UUID) {
    if loudspeaker.withLock({ $0.remove(uuid) != nil && $0.isEmpty }) {
      CallAudioSession.choose(loudspeaker: false)
    }
  }

  public func reportConnected(uuid: UUID) async {
    guard outgoing.withLock({ $0.contains(uuid) }) else { return }
    provider.reportOutgoingCall(with: uuid, connectedAt: nil)
  }

  public func reportEnded(uuid: UUID, reason: CallSystemEndReason) async {
    outgoing.withLock { _ = $0.remove(uuid) }
    rings.withLock { _ = $0.ringing.removeValue(forKey: uuid) }
    forgetLoudspeaker(uuid)
    let cx: CXCallEndedReason =
      switch reason {
      case .remoteEnded: .remoteEnded
      case .unanswered: .unanswered
      case .failed: .failed
      case .declinedElsewhere: .declinedElsewhere
      case .answeredElsewhere: .answeredElsewhere
      }
    provider.reportCall(with: uuid, endedAt: nil, reason: cx)
  }

  public func reportMuted(uuid: UUID, muted: Bool) async {
    do {
      try await controller.request(
        CXTransaction(action: CXSetMutedCallAction(call: uuid, muted: muted)))
    } catch { log.debug("Mute not mirrored on the system") }
  }

  /// Whether the call `uuid` is still up on the system.
  public func isOn(uuid: UUID) -> Bool {
    controller.callObserver.calls.contains { $0.uuid == uuid && !$0.hasEnded }
  }

  public func requestAnswer(uuid: UUID) async {
    do { try await controller.request(CXTransaction(action: CXAnswerCallAction(call: uuid))) } catch
    { log.debug("Answer not mirrored on the system") }
  }

  public func requestEnd(uuid: UUID) async {
    do { try await controller.request(CXTransaction(action: CXEndCallAction(call: uuid))) } catch {
      log.debug("End not mirrored on the system")
    }
  }

  /// Reports an incoming call without a suspension point, for the PushKit callback, which must
  /// report before it returns. `completion` runs with whether CallKit accepted the call.
  func reportIncomingNow(
    uuid: UUID, opensApp: Bool, completion: @escaping @Sendable (Bool) -> Void
  ) {
    let update = opensApp ? openingUpdate : Self.update(hasVideo: false)
    let isNew = noteReported(uuid)
    provider.reportNewIncomingCall(with: uuid, update: update) { [weak self] error in
      self?.noteAnswered(uuid, taken: error == nil, isNew: isNew)
      completion(error == nil)
    }
  }

  // MARK: - CXProviderDelegate

  public func providerDidReset(_ provider: CXProvider) {
    outgoing.withLock { $0.removeAll() }
    rings.withLock { $0.ringing.removeAll() }
    loudspeaker.withLock { $0.removeAll() }
    CallAudioSession.choose(loudspeaker: false)
    audioActive.withLock { $0 = false }
    CallAudioOwnership.set(held: false)
    sink.yield(.reset)
  }

  public func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
    let uuid = action.callUUID
    rings.withLock { _ = $0.own.insert(uuid) }
    configureAudioSession()
    provider.reportOutgoingCall(with: action.callUUID, startedConnectingAt: nil)
    action.fulfill()
  }

  public func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
    configureAudioSession()
    sink.yield(.answer(action.callUUID))
    action.fulfill()
  }

  public func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
    let uuid = action.callUUID
    let source = endSource(of: uuid)
    outgoing.withLock { _ = $0.remove(uuid) }
    forgetLoudspeaker(uuid)
    sink.yield(.end(uuid, source))
    action.fulfill()
  }

  public func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
    sink.yield(.mute(action.callUUID, action.isMuted))
    action.fulfill()
  }

  /// Sets the session before CallKit activates it, in the perform of the start and the answer.
  /// CallKit activates it in whatever category it was left in, solo ambient on a fresh launch,
  /// where neither the voice processing unit nor LiveKit's audio engine can start.
  private func configureAudioSession(_ session: AVAudioSession = .sharedInstance()) {
    CallAudioSession.apply(loudspeaker: loudspeaker.withLock { !$0.isEmpty }, to: session)
  }

  public func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
    // The perform already set the session; a session activated for a call placed some other way
    // still gets it
    // A re-activation after an interruption keeps the route the person picked meanwhile
    CallAudioSession.apply(loudspeaker: CallAudioSession.isLoudspeaker, to: audioSession)
    audioActive.withLock { $0 = true }
    CallAudioOwnership.set(held: true)
    CallAudioSession.logState("activated", audioSession)
    sink.yield(.audioSession(active: true))
  }

  @objc private func routeChanged(_ notification: Notification) {
    guard audioActive.withLock({ $0 }) else { return }
    let reason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
    CallAudioSession.logState("route change \(reason)")
    WebRtcMediaEngine.active?.logAudioProcessing()
  }

  public func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
    audioActive.withLock { $0 = false }
    CallAudioOwnership.set(held: false)
    sink.yield(.audioSession(active: false))
  }
}
