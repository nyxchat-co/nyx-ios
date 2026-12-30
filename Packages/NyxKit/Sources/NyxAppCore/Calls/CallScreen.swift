import AVFoundation
import FeatureChat
import NyxCall
import NyxCallProtocol
import NyxDesignSystem
import NyxDomain
import NyxL10n
import Observation
import SwiftUI

/// The state of the call screen: the call's state, whether the screen shows it, and the local
/// controls. The screen shows while a call is in any phase, and for two seconds after one ends
/// while the app is on screen. A ring that began off screen shows once it has gone on for a second
/// with the app on screen: its deadline or a cancel may have waited for the app.
@MainActor
@Observable
public final class CallScreenModel {
  public private(set) var state = CallState()
  public private(set) var isVisible = false
  /// When the call connected, on this screen's clock, for the timer.
  public private(set) var connectedAt: Date?
  private(set) var route = CallAudioRoute.earpiece
  private(set) var externalRoutes: [CallAudioRoute] = []
  public var isCameraOn = false
  /// Whether our camera is the front one, whose preview is drawn mirrored like a mirror.
  public internal(set) var isFrontCamera = true
  /// Whether frames of the remote video are arriving: not while the other side's camera is off.
  public private(set) var remoteVideoLive = false
  /// True while the PIN is asked for to answer the waiting call.
  public private(set) var isWaitingPinPending = false
  private(set) var hideTask: Task<Void, Never>?
  /// The user declined with this screen's own button, so the ended screen is the answer to the tap.
  private var declinedHere = false
  /// The ended call stays off the screen: a further update of the same ended state must
  /// not bring it up.
  private var endedUnseen = false
  /// The incoming ring has not shown yet, as the app was off screen; `ringTask` shows it.
  private var ringUnseen = false
  private var ringTask: Task<Void, Never>?
  /// The person answered with the app closed, locked or behind another one, this call or one that
  /// went over into it.
  private var cameFromOutside = false
  /// The chat of the last call that connected since, which opens once no call is left.
  private var returnChat: String?
  private let calls: any CallsFacade
  /// Opens the paywall: a call ended for want of a subscription.
  private let onNeedsSubscription: @MainActor () -> Void
  private let microphone: @MainActor () async -> Bool
  private let isOnScreen: @MainActor () -> Bool
  /// Whether the app is in front and unlocked.
  private let isInFront: @MainActor () -> Bool
  private let isLocked: @MainActor () -> Bool
  /// The wait before an ended call goes from the screen.
  private let endedShown: @MainActor () async -> Void
  /// The ended screen went, and the person came to the call in this chat from outside the app,
  /// which is in front or locked.
  private let onReturn: @MainActor (_ conversationID: String) -> Void

  public init(
    calls: any CallsFacade, microphone: @escaping @MainActor () async -> Bool = { true },
    isOnScreen: @escaping @MainActor () -> Bool = { true },
    isInFront: @escaping @MainActor () -> Bool = { true },
    isLocked: @escaping @MainActor () -> Bool = { false },
    endedShown: @escaping @MainActor () async -> Void = {
      try? await Task.sleep(for: .seconds(2))
    },
    onNeedsSubscription: @escaping @MainActor () -> Void = {},
    onReturn: @escaping @MainActor (_ conversationID: String) -> Void = { _ in }
  ) {
    self.calls = calls
    self.microphone = microphone
    self.isOnScreen = isOnScreen
    self.isInFront = isInFront
    self.isLocked = isLocked
    self.endedShown = endedShown
    self.onReturn = onReturn
    self.onNeedsSubscription = onNeedsSubscription
  }

  public func observe() async {
    var isFirst = true
    for await next in calls.observeState() {
      let before = state.phase
      // The first state is a call's from before this screen watched
      let beganUnseen = isFirst || !isOnScreen()
      isFirst = false
      // The question about an answered ring stays open as its call is read
      if pendingMailboxAnswer != nil, pendingAnswerCallID == nil, next.isNonTerminal {
        pendingAnswerCallID = next.callID
      }
      followAnswer(next, after: before, isUnseen: beganUnseen)
      // The camera of a new call is the front one and off, whatever it was in the last call. Glare
      // goes on as the call the person placed
      if next.callID != state.callID {
        isFrontCamera = true
        if ![.preparing, .offered].contains(before) { isCameraOn = false }
      }
      // The call that waited rings or is answered as a voice call
      if let waiting = state.waiting, next.callID == waiting.callID { isCameraOn = false }
      state = next
      // A call that ended, or whose waiting call went, takes its open IP warning with it: the
      // warning never asks to answer a call that is no longer there
      if next.phase == .ended || next.phase == .idle || next.callID != pendingAnswerCallID {
        pendingMailboxAnswer = nil
        pendingAnswerCallID = nil
      }
      if next.waiting?.callID != pendingWaitingWarning { pendingWaitingWarning = nil }
      showHeldAnswer()
      connectedAt = next.connectedAtMs == nil ? nil : (connectedAt ?? .now)
      hideTask?.cancel()
      switch next.phase {
      case .pendingUnlock, .ringing:
        endedUnseen = false
        declinedHere = false
        if next.direction == .incoming, ringUnseen || beganUnseen {
          ringUnseen = true
          isVisible = false
          cameOnScreen()
        } else {
          isVisible = true
        }
      case .idle:
        forgetRing()
        isVisible = false
        declinedHere = false
        endedUnseen = false
        route = .earpiece
        isCameraOn = false
        isFrontCamera = true
        isWaitingPinPending = false
      case .ended
      where endedUnseen || before == .idle
        || Self.declinedElsewhere(before: before, next, declinedHere: declinedHere)
        || ((ringUnseen || !isOnScreen()) && next.failure != .needsSubscription):
        // Declined from the system's own call UI or notice, or ended with the app in the
        // background: nothing opens for it
        forgetRing()
        endedUnseen = true
        isWaitingPinPending = false
        isVisible = false
        returnToChat(after: next)
      case .ended:
        forgetRing()
        isWaitingPinPending = false
        isVisible = true
        if next.failure == .needsSubscription, before != .ended { onNeedsSubscription() }
        hideTask = Task { [weak self, endedShown] in
          await endedShown()
          if !Task.isCancelled { self?.leaveEnded(next) }
        }
      case .preparing:
        endedUnseen = false
        declinedHere = false
        isCameraOn = next.media.contains(.video)
        isFrontCamera = true
        isVisible = true
      default:
        forgetRing()
        endedUnseen = false
        declinedHere = false
        isVisible = true
      }
    }
  }

  private func followAnswer(_ next: CallState, after before: CallPhase, isUnseen: Bool) {
    if [.idle, .ended].contains(before), next.isNonTerminal {
      cameFromOutside = false
      returnChat = nil
    }
    let rings: [CallPhase] = [.idle, .pendingUnlock, .ringing]
    let isTaken = rings.contains(before) && !rings.contains(next.phase)
    if next.direction == .incoming, next.phase == .unlocking || (isTaken && isUnseen) {
      cameFromOutside = true
    }
    if next.phase == .active, cameFromOutside { returnChat = next.peer?.conversationID }
  }

  private func leaveEnded(_ call: CallState) {
    endedUnseen = true
    isVisible = false
    returnToChat(after: call)
  }

  private func returnToChat(after call: CallState) {
    defer { returnChat = nil }
    guard let returnChat, call.failure != .needsSubscription, isInFront() || isLocked()
    else { return }
    onReturn(returnChat)
  }

  /// The app is on screen: a ring that has not shown does so if it goes on for a second.
  func cameOnScreen() {
    guard ringUnseen, ringTask == nil, isOnScreen() else { return }
    showHeldAnswer()
    ringTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(1))
      if !Task.isCancelled { self?.showRing() }
    }
  }

  private func showRing() {
    guard ringUnseen else { return }
    forgetRing()
    isVisible = true
  }

  private func forgetRing() {
    ringTask?.cancel()
    ringTask = nil
    ringUnseen = false
  }

  /// The app went to the background: an ended call does not wait there for the person's return, and
  /// a ring shows then as one that began there.
  func leftScreen() {
    if state.direction == .incoming, [.pendingUnlock, .ringing].contains(state.phase) {
      forgetRing()
      ringUnseen = true
      isVisible = false
    }
    guard state.phase == .ended, state.failure != .needsSubscription else { return }
    hideTask?.cancel()
    leaveEnded(state)
  }

  /// The media of an answer that waits for the person to accept the IP warning of a mailbox call.
  private(set) var pendingMailboxAnswer: Set<CallMedia>?
  /// The call the open IP warning was shown for: the person's answer counts for that call only. Nil
  /// for a ring they answered whose call is not read yet.
  private var pendingAnswerCallID: String?

  /// Another call may ring by the time the system's questions are answered: the tap was not for it.
  func answer(_ media: Set<CallMedia>) {
    let callID = state.callID
    Task {
      if await calls.incomingNeedsMailboxWarning() {
        pendingAnswerCallID = state.callID
        pendingMailboxAnswer = media
      } else if await microphone() {
        let media = await CallCameraAccess.allowing(media)
        guard state.callID == callID else { return }
        isCameraOn = media.contains(.video)
        await calls.answer(media: media)
      }
    }
  }

  /// Whether the IP warning of the ringing or the waiting call is open.
  var showsIpWarning: Bool { pendingMailboxAnswer != nil || pendingWaitingWarning != nil }

  func confirmMailboxAnswer() {
    guard let media = pendingMailboxAnswer else { return }
    let callID = pendingAnswerCallID
    pendingMailboxAnswer = nil
    pendingAnswerCallID = nil
    Task {
      guard let callID else { return await calls.confirmMailboxWarning(callID: nil) }
      // An answer the system took goes on without the microphone
      let isHeld = await calls.heldMailboxAnswer() != nil
      guard await microphone() || isHeld else { return }
      let media = await CallCameraAccess.allowing(media)
      guard state.callID == callID else { return }
      isCameraOn = media.contains(.video)
      await calls.confirmMailboxWarning(callID: callID)
      await calls.answer(media: media)
    }
  }

  /// The ID of the waiting call whose IP warning the person is asked about.
  private(set) var pendingWaitingWarning: String?

  func confirmWaitingWarning() {
    guard let callID = pendingWaitingWarning else { return }
    pendingWaitingWarning = nil
    Task {
      await calls.confirmMailboxWarning(callID: callID)
      await calls.endAndAnswerWaiting()
    }
  }

  func cancelWaitingWarning() { pendingWaitingWarning = nil }

  /// Ends the running call and answers the waiting one, once a mailbox's IP warning is accepted.
  private func answerWaiting() async {
    let callID = state.waiting?.callID
    guard await microphone(), state.waiting?.callID == callID else { return }
    if await calls.waitingNeedsMailboxWarning(), let callID {
      pendingWaitingWarning = callID
    } else {
      await calls.endAndAnswerWaiting()
    }
  }

  func cancelMailboxAnswer() {
    pendingMailboxAnswer = nil
    pendingAnswerCallID = nil
    // An answer the system took and the controller holds is declined with the cancel
    Task { await calls.declineHeldMailboxAnswer() }
  }

  /// The app is on screen: an answer held for the IP warning asks for it now.
  func showHeldAnswer() {
    let callID = state.callID
    Task {
      let media = await calls.heldMailboxAnswer()
      guard state.callID == callID, state.isNonTerminal else { return }
      if let media {
        pendingAnswerCallID = callID
        pendingMailboxAnswer = media
        // The person answered it already, and the question is on this screen
        if isOnScreen() { showRing() }
      } else if state.phase == .fetching {
        // A lock took the answer back
        pendingMailboxAnswer = nil
      }
    }
  }

  func decline() {
    declinedHere = true
    Task { await calls.decline() }
  }

  /// A ring ended as declined, though not by this screen's button: the system's decline.
  nonisolated static func declinedElsewhere(
    before: CallPhase, _ ended: CallState, declinedHere: Bool
  ) -> Bool {
    let rang = [.pendingUnlock, .ringing, .unlocking, .fetching].contains(before)
    return rang && ended.outcome == .declined && !declinedHere
  }
  func pinSucceeded() {
    let answersWaiting = isWaitingPinPending
    isWaitingPinPending = false
    Task {
      await calls.pinEntered()
      if answersWaiting { await answerWaiting() }
    }
  }
  func hangUp() { Task { await calls.hangUp() } }
  func toggleMute() {
    let muted = !state.isMuted
    Task { await calls.setMuted(muted) }
  }
  func select(_ route: CallAudioRoute) {
    self.route = route
    switch route {
    case .earpiece, .speaker: Task { await calls.setSpeaker(route == .speaker) }
    case .bluetooth, .wired: route.select()
    }
  }
  func toggleSpeaker() { select(route == .speaker ? .earpiece : .speaker) }

  func watchAudioRoute() async {
    refreshRoute()
    for await _ in NotificationCenter.default.notifications(
      named: AVAudioSession.routeChangeNotification)
    {
      refreshRoute()
    }
  }

  func watchRemoteVideo() async {
    while !Task.isCancelled {
      let live = WebRtcMediaEngine.active?.remoteVideoIsLive ?? false
      if live != remoteVideoLive { remoteVideoLive = live }
      try? await Task.sleep(for: .milliseconds(250))
    }
  }

  private func refreshRoute() {
    route = CallAudioRoute.current
    externalRoutes = CallAudioRoute.external
  }
  /// Set when turning the camera on found it refused, for the dialog that leads to Settings.
  var cameraRefused = false

  func toggleCamera() {
    if isCameraOn {
      isCameraOn = false
      Task { await calls.setCameraEnabled(false) }
      return
    }
    Task {
      guard await CallCameraAccess.granted() else {
        cameraRefused = true
        return
      }
      isCameraOn = true
      await calls.setCameraEnabled(true)
    }
  }
  func flip() {
    Task {
      await calls.flipCamera()
      isFrontCamera = WebRtcMediaEngine.active?.usesFrontCamera ?? true
    }
  }
  /// Answering the waiting call names its caller, so a locked session asks for the PIN first.
  func endAndAnswerWaiting() {
    if state.isNamed {
      Task { await answerWaiting() }
    } else {
      isWaitingPinPending = true
    }
  }
  func declineWaiting() { Task { await calls.declineWaiting() } }

  /// The caller the strip shows. While a nameless first call only rings, the PIN is that call's.
  var secondCaller: WaitingCall? {
    state.isNamed || state.holdsLockClose ? state.waiting : nil
  }
}

/// The call over the whole app (`docs/protocols/calls.md`, "On the device"), always on the dark
/// palette: a generic "Nyx" ring until the PIN, the contact's name after it, a swipe handle to
/// answer or decline an incoming call, and speaker, mute, camera, flip and hang up in one. A second
/// incoming call shows as a card with "end and answer" and "decline".
struct CallScreen: View {
  let model: CallScreenModel
  /// The PIN step, shown over the call while it waits to be unlocked.
  let pin: () -> AnyView
  @Environment(\.scenePhase) private var scenePhase

  private static let theme = NyxTheme.dark
  private var colors: NyxPalette { Self.theme.colors }
  private static let avatarCentre = 0.3
  private static let controlsBottomPadding: CGFloat = .ui(32)

  var body: some View {
    let state = model.state
    ZStack {
      LinearGradient(
        colors: [colors.background.color, colors.mediaScrim.color], startPoint: .top,
        endPoint: .bottom
      )
      .ignoresSafeArea()
      ZStack {
        if showsVideo(state) {
          videoLayout(state)
        } else {
          VStack(spacing: 0) {
            secondCaller
            audioLayout(state)
          }
        }
        if state.phase == .unlocking || model.isWaitingPinPending { pin() }
      }
      .modalBlur(model.showsIpWarning)
      if model.pendingMailboxAnswer != nil {
        GroupConfirmationModal(
          texts: .callIpAnswer, onConfirm: model.confirmMailboxAnswer,
          onDismiss: model.cancelMailboxAnswer)
      }
      if model.pendingWaitingWarning != nil {
        GroupConfirmationModal(
          texts: .callIpAnswer, onConfirm: model.confirmWaitingWarning,
          onDismiss: model.cancelWaitingWarning)
      }
    }
    .onChange(of: scenePhase, initial: true) { _, phase in
      if phase == .active { model.showHeldAnswer() }
    }
    .onChange(of: state.phase) { _, _ in model.showHeldAnswer() }
    .task { await model.watchAudioRoute() }
    .cameraRefusedAlert(
      isPresented: Binding(get: { model.cameraRefused }, set: { model.cameraRefused = $0 })
    )
    .task { await model.watchRemoteVideo() }
    .environment(\.nyxTheme, Self.theme)
    .environment(\.nyxContentColor, Self.theme.colorScheme.onBackground)
    .environment(\.colorScheme, .dark)
  }

  /// Video and the contact's picture follow the name: neither shows while the session is closed.
  /// The media keeps running behind the generic screen.
  private func isVideoCall(_ state: CallState) -> Bool {
    state.isNamed && state.media.contains(.video)
      && (state.phase == .active || state.phase == .reconnecting)
  }

  /// A shared screen is drawn whole, a camera fills the screen.
  static func remoteFit(_ state: CallState) -> CallVideoView.Fit {
    state.remoteScreenSharing ? .whole : .fill
  }

  /// What colours the caller's avatar. An unnamed call, as on a locked phone or in a hidden chat,
  /// takes no seed: the colour of a chat would say whose call it is.
  static func avatarSeed(_ state: CallState) -> String {
    namedPeer(state)?.conversationID ?? ""
  }

  private func showsVideo(_ state: CallState) -> Bool {
    isVideoCall(state) && model.remoteVideoLive
  }

  private func audioLayout(_ state: CallState) -> some View {
    GeometryReader { proxy in
      // A second caller's card leaves less room, and the controls need it more than the avatar
      ViewThatFits(in: .vertical) {
        audioColumn(state, height: proxy.size.height, hasAvatar: true)
        audioColumn(state, height: proxy.size.height, hasAvatar: model.secondCaller == nil)
      }
      .frame(maxWidth: .infinity)
      .overlay(alignment: .topTrailing) {
        if isVideoCall(state) && model.isCameraOn {
          CallVideoView(source: .local)
            .scaleEffect(x: model.isFrontCamera ? -1 : 1, y: 1)
            .frame(width: .ui(104), height: .ui(144))
            .clipShape(RoundedRectangle(cornerRadius: .ui(16)))
            .padding(.ui(16))
        }
      }
    }
  }

  private func audioColumn(
    _ state: CallState, height: CGFloat, hasAvatar: Bool
  ) -> some View {
    VStack(spacing: 0) {
      if hasAvatar {
        CallAvatar(
          name: Self.title(state), seed: Self.avatarSeed(state),
          picture: Self.picture(state), rings: rings(state)
        )
        .padding(.top, height * Self.avatarCentre - CallAvatar.size / 2)
      }
      nameAndStatus(state).padding(.top, hasAvatar ? CallAvatar.reach + 16 : 16)
      Spacer(minLength: 0)
      controls(state)
        .padding(.bottom, Self.controlsBottomPadding)
    }
  }

  private func videoLayout(_ state: CallState) -> some View {
    VStack(spacing: 0) {
      ZStack(alignment: .topTrailing) {
        PinchZoom(isEnabled: state.remoteScreenSharing) {
          // The peer's camera is shown as in a mirror, its facing is not signalled; a shared
          // screen never is. Only the drawing is mirrored, never what is sent.
          CallVideoView(
            source: .remote, token: state.remoteVideo ? 1 : 0, fit: Self.remoteFit(state)
          )
          .scaleEffect(x: state.remoteScreenSharing ? 1 : -1, y: 1)
        }
        .accessibilityHidden(true)
        VStack(alignment: .trailing, spacing: 0) {
          secondCaller
          if model.isCameraOn {
            CallVideoView(source: .local)
              .scaleEffect(x: model.isFrontCamera ? -1 : 1, y: 1)
              .frame(width: .ui(104), height: .ui(144))
              .clipShape(RoundedRectangle(cornerRadius: .ui(16)))
              .padding(.ui(16))
          }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .clipped()
      VStack(spacing: .ui(24)) {
        nameAndStatus(state)
        controls(state)
      }
      .padding(.vertical, .ui(24))
      .frame(maxWidth: .infinity)
      .background(colors.background.color)
    }
  }

  private func nameAndStatus(_ state: CallState) -> some View {
    VStack(spacing: .ui(4)) {
      Text(Self.title(state))
        .nyxTextStyle(NyxTypography.titleLarge)
        .foregroundStyle(colors.content.color)
      statusText(state)
        .nyxTextStyle(NyxTypography.bodyLarge)
        .foregroundStyle(colors.content.copy(alpha: 0.7).color)
    }
    .multilineTextAlignment(.center)
    .padding(.horizontal, .ui(24))
  }

  private func rings(_ state: CallState) -> Bool {
    switch state.phase {
    case .pendingUnlock, .ringing: state.direction == .incoming
    case .preparing, .offered: true
    default: false
    }
  }

  /// The contact the screen may name: nobody while the session is closed, nor in a hidden chat.
  static func namedPeer(_ state: CallState) -> CallPeer? {
    guard state.isNamed, let peer = state.peer, !peer.isHidden else { return nil }
    return peer
  }

  /// The name on the screen: the contact's when it may name them, "Nyx" otherwise.
  static func title(_ state: CallState) -> String {
    namedPeer(state)?.displayName ?? L10n.string(.callCallerGeneric)
  }

  /// The contact's picture, shown with their name.
  static func picture(_ state: CallState) -> AttachmentImageRef? { namedPeer(state)?.picture }

  static func duration(_ seconds: TimeInterval) -> String {
    let whole = max(0, Int(seconds))
    return String(format: "%02d:%02d", whole / 60, whole % 60)
  }

  @ViewBuilder private func statusText(_ state: CallState) -> some View {
    if state.phase == .active {
      let start = model.connectedAt ?? .now
      TimelineView(.periodic(from: start, by: 1)) { context in
        Text(Self.duration(context.date.timeIntervalSince(start))).monospacedDigit()
      }
    } else {
      Text(status(state))
    }
  }

  private func status(_ state: CallState) -> String {
    switch state.phase {
    case .preparing, .offered: return L10n.string(.callCalling)
    case .pendingUnlock: return L10n.string(.callNotificationIncoming)
    case .ringing:
      guard state.isNamed else { return L10n.string(.callNotificationIncoming) }
      return L10n.string(state.media.contains(.video) ? .callIncomingVideo : .callIsCalling)
    case .unlocking, .fetching, .accepting, .connecting: return L10n.string(.callConnecting)
    case .reconnecting: return L10n.string(.callReconnecting)
    case .ended: return endedText(state)
    case .active, .idle: return ""
    }
  }

  private func endedText(_ state: CallState) -> String {
    let name = Self.title(state)
    switch state.failure {
    case .notCallable?: return L10n.string(.callErrorNotCallable, name)
    case .rateLimited?: return L10n.string(.callErrorRateLimited)
    case .needsSubscription?: return L10n.string(.callErrorNeedsSubscription)
    case .unavailable?, .notSupported?, .noGrant?: return L10n.string(.callErrorUnavailable)
    case .mediaFailed?: return L10n.string(.callErrorMedia)
    case nil:
      switch state.outcome {
      case .declined?: return L10n.string(.callDeclined)
      case .busy?: return L10n.string(.callBusy)
      default: return L10n.string(.callEnded)
      }
    }
  }

  @ViewBuilder private func controls(_ state: CallState) -> some View {
    switch state.phase {
    case .pendingUnlock, .unlocking, .ringing:
      incomingButtons(state)
    case .fetching:
      hangUpButton(state)
    case .ended, .idle:
      EmptyView()
    default:
      HStack(spacing: 0) {
        HStack(spacing: 0) {
          CallIconButton(
            label: model.state.isMuted ? L10n.string(.callUnmute) : L10n.string(.callMute),
            control: .mute, isOn: model.state.isMuted
          ) { model.toggleMute() }
          .frame(maxWidth: .infinity)
          speakerControl
            .frame(maxWidth: .infinity)
        }
        hangUpButton(state)
        HStack(spacing: 0) {
          CallIconButton(
            label: L10n.string(model.isCameraOn ? .callCameraOff : .callCameraOn),
            control: .camera, isOn: model.isCameraOn
          ) { model.toggleCamera() }
          .frame(maxWidth: .infinity)
          if model.isCameraOn {
            CallIconButton(label: L10n.string(.callFlipCamera), control: .flip) {
              model.flip()
            }
            .frame(maxWidth: .infinity)
          }
        }
      }
      .padding(.horizontal, .ui(16))
    }
  }

  private func hangUpButton(_ state: CallState) -> some View {
    CallCircleButton(
      label: L10n.string(.callHangUp), icon: .phoneFilled, rotation: .degrees(135),
      tone: showsVideo(state) ? .glass : .decline
    ) { model.hangUp() }
  }

  private var speakerControl: some View {
    CallSpeakerControl(
      route: model.route, externalRoutes: model.externalRoutes, toggle: model.toggleSpeaker,
      select: model.select)
  }

  private func incomingButtons(_ state: CallState) -> some View {
    let withVideo = state.isNamed && state.media.contains(.video)
    return CallAnswerHandle(
      withVideo: withVideo,
      answer: { model.answer(withVideo ? [.audio, .video] : [.audio]) },
      answerWithoutVideo: { model.answer([.audio]) },
      decline: { model.decline() })
  }

  @ViewBuilder private var secondCaller: some View {
    if model.secondCaller != nil {
      SecondCallerCard(answer: model.endAndAnswerWaiting, decline: model.declineWaiting)
    }
  }
}
