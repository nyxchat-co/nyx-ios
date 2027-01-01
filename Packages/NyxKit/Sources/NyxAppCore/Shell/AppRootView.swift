import FeatureBackup
import FeatureChat
import FeatureChats
import FeatureContacts
import FeatureLock
import NyxAttachments
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import SwiftUI

/// The root of the app's scene: nyx-android's `AppContent`, the banner over the navigation, and
/// the security warning over everything, with the app blurred behind it.
///
/// The banner shows an error while one is up, and otherwise the network's state: no connection,
/// a poor one, a wrong clock on this phone, or a newer version while connected. While the mediator
/// asks for a newer build than this one, "Update Nyx to keep sending" takes the whole window until the
/// user dismisses it to read. The warning shows while the device is
/// insecure and the user has not acknowledged it; the integrity check runs as the root appears.
/// The privacy cover hides the scene while it is not active or is being captured, while the
/// "Screen security" switch is on, which it is by default in every build, as Android's
/// `FLAG_SECURE` follows the same switch.
public struct AppRootView: View {
  let shell: AppShell

  @State private var appearance: AppearanceViewModel

  public init(shell: AppShell) {
    self.shell = shell
    _appearance = State(
      initialValue: AppearanceViewModel(store: shell.container.themeModeStore))
  }

  /// What of the root is blurred behind the modal that is in front.
  enum Blurred {
    case nothing
    /// The app without the call screens, which are above the security warning.
    case app
    case appAndCalls
  }

  /// The IP question of a group ring opens over everything, a security warning of any risk over
  /// the app only.
  static func blurred(warning: DeviceIntegrity?, askingAbout callId: String?) -> Blurred {
    if callId != nil { return .appAndCalls }
    return warning == nil ? .nothing : .app
  }

  /// The offer of Standard as the root draws it.
  static func offerOnScreen(
    _ offer: StandardOffer?, isPastOnboarding: Bool, isAuthenticated: Bool, isBlocked: Bool,
    isCovered: Bool
  ) -> StandardOffer? {
    isPastOnboarding && isAuthenticated && !isBlocked && !isCovered ? offer : nil
  }

  /// Whether something lies where the offer would: a call's screens, the security warning, the IP
  /// question of a group ring, or the cover of an app that is not active.
  static func isOfferCovered(
    isSceneActive: Bool, showsCall: Bool, showsGroupCall: Bool, showsWarning: Bool,
    isAsking: Bool
  ) -> Bool {
    !isSceneActive || showsCall || showsGroupCall || showsWarning || isAsking
  }

  /// The content reads the palette from its environment, so the theme is applied above it. The
  /// first frame takes the stored choice, and a change redraws the app in place.
  public var body: some View {
    let direction = AppLayoutDirection(L10n.language)
    return AppRootContent(shell: shell)
      // The layout follows the language picked in the app, which the system's does not tell. The
      // views UIKit draws (the navigation bar, sheets, the notice window) take it from the
      // semantic attribute, and the root is made again so that no view keeps the old direction.
      .environment(\.layoutDirection, direction.swiftUI)
      .id(direction)
      .onChange(of: direction, initial: true) { _, direction in direction.applyToUIKit() }
      .appLocale()
      .nyxTheme(appearance.mode)
      .task { await appearance.observe() }
  }
}

/// The layout direction of the app language, which the system's language does not decide.
enum AppLayoutDirection: Hashable {
  case leftToRight
  case rightToLeft

  init(_ language: AppLanguage) {
    self = language.isRightToLeft ? .rightToLeft : .leftToRight
  }

  var swiftUI: LayoutDirection { self == .rightToLeft ? .rightToLeft : .leftToRight }

  var semanticContentAttribute: UISemanticContentAttribute {
    self == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
  }

  /// Sets the attribute for the views made from now on and for the windows that are open.
  @MainActor func applyToUIKit() {
    UIView.appearance().semanticContentAttribute = semanticContentAttribute
    for scene in UIApplication.shared.connectedScenes {
      guard let windowScene = scene as? UIWindowScene else { continue }
      for window in windowScene.windows {
        window.semanticContentAttribute = semanticContentAttribute
      }
    }
  }
}

private struct AppRootContent: View {
  let shell: AppShell

  /// The call screen's state, over the app while a call is up.
  @State private var call: CallScreenModel
  @State private var callPin: LogInViewModel
  /// The group call screen and the in-app ring of a group call.
  @State private var groupCall: GroupCallScreenModel
  @State private var groupRing: GroupCallRingModel
  /// The "Screen security" switch, which the privacy cover follows.
  @State private var screenSecurity: ScreenSecurityModel

  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.nyxTheme) private var theme

  init(shell: AppShell) {
    self.shell = shell
    _call = State(
      initialValue: CallScreenModel(
        calls: shell.container.callsService,
        microphone: { [microphone = shell.container.callMicrophone] in await microphone.allows() },
        isOnScreen: { UIApplication.shared.applicationState != .background },
        isInFront: { [session = shell.container.authenticationStateManager] in
          UIApplication.shared.applicationState == .active && !session.isLocked
        },
        isLocked: { [session = shell.container.authenticationStateManager] in session.isLocked },
        onNeedsSubscription: {
          shell.container.openPaywall(.call)
        },
        onReturn: { chat in Task { await shell.openChat(afterCallWith: chat) } }))
    _groupCall = State(
      initialValue: GroupCallScreenModel(
        calls: shell.container.groupCallsService,
        groupName: { [container = shell.container] in await container.groupName($0) },
        members: { [container = shell.container] in container.groupMembers($0) },
        observeOwnPicture: { [container = shell.container] in container.ownPicture() },
        locked: shell.container.authenticationStateManager.observeIsLocked(),
        answers: shell.container.groupCallAnswer,
        isOnScreen: { UIApplication.shared.applicationState != .background },
        isInFront: { UIApplication.shared.applicationState == .active },
        onNeedsSubscription: { shell.container.openPaywall(.call) },
        onReturn: { shell.openChat(afterCallIn: $0) }))
    _groupRing = State(initialValue: shell.container.makeGroupCallRingModel())
    _callPin = State(initialValue: shell.callPinViewModel())
    _screenSecurity = State(
      initialValue: ScreenSecurityModel(store: shell.container.screenSecurityStore))
  }

  /// A call answered while the session was parked waits at its PIN step, or for the PIN of "end
  /// and answer": a resume of the session is that step.
  private func answerAtTheResume() async {
    let session = shell.container.authenticationStateManager
    var wasParked = session.isParked
    for await parked in session.observeIsParked() {
      if wasParked, !parked, session.isAuthenticated, !session.isLocked { call.pinSucceeded() }
      wasParked = parked
    }
  }

  /// The call that is up while the app is on screen: its microphone is checked, once the IP question
  /// about it is answered.
  private var checkedCall: String? {
    guard scenePhase == .active, call.state.question == nil else { return nil }
    switch call.state.phase {
    case .accepting, .connecting, .active, .reconnecting: return call.state.callID
    default: break
    }
    switch groupCall.state.phase {
    case .joining, .active, .reconnecting: return groupCall.state.callId
    case .idle, .ended: return nil
    }
  }

  /// Below the gates that block the app: a superseded or outdated phone shows no call over them.
  private var showsCall: Bool {
    call.isVisible && !shell.superseded.isSuperseded && !shell.updateRequired.showsFullScreen
  }

  private var showsGroupCall: Bool {
    (groupCall.isVisible || groupCall.isConnecting) && !showsCall && !shell.superseded.isSuperseded
      && !shell.updateRequired.showsFullScreen
  }

  /// In the background the system has the screen. An inactive scene still counts: a hand over the
  /// sensor must not end what it started.
  private var callDisplay: CallDisplay {
    if scenePhase == .background { return CallDisplay() }
    if showsCall {
      return CallDisplay(
        call.state, showsVideo: call.isCameraOn || call.remoteVideoLive, route: call.route)
    }
    return showsGroupCall ? CallDisplay(groupCall.state) : CallDisplay()
  }

  /// The offer of Standard to show: past onboarding and the PIN, so the sheet goes with the lock,
  /// never over a gate that blocks the app, and only while it would be on top.
  private var standardOffer: StandardOffer? {
    AppRootView.offerOnScreen(
      shell.standardOffer.offer, isPastOnboarding: shell.router.isPastOnboarding,
      isAuthenticated: shell.isAuthenticated,
      isBlocked: shell.superseded.isSuperseded || shell.updateRequired.showsFullScreen,
      isCovered: AppRootView.isOfferCovered(
        isSceneActive: scenePhase == .active, showsCall: showsCall, showsGroupCall: showsGroupCall,
        showsWarning: shell.securityWarning.warningToShow != nil
          && !shell.securityWarning.pendingFindings.isEmpty,
        isAsking: groupRing.ipWarningCallId != nil))
  }

  /// The devices to ask about, under the same conditions and under the offer. An inactive scene
  /// keeps the sheet, which the PIN prompt in front of it must outlive.
  private var relinkDevices: [RelinkDevice] {
    let isUp =
      shell.router.isPastOnboarding && shell.isAuthenticated && !shell.superseded.isSuperseded
      && !shell.updateRequired.showsFullScreen && standardOffer == nil && groupRing.offer == nil
      && !AppRootView.isOfferCovered(
        isSceneActive: scenePhase != .background, showsCall: showsCall,
        showsGroupCall: showsGroupCall,
        showsWarning: shell.securityWarning.warningToShow != nil
          && !shell.securityWarning.pendingFindings.isEmpty,
        isAsking: groupRing.ipWarningCallId != nil)
    return isUp ? shell.relink.asked : []
  }

  var body: some View {
    let blurred = AppRootView.blurred(
      warning: shell.securityWarning.warningToShow, askingAbout: groupRing.ipWarningCallId)
    VStack(spacing: 0) {
      AppBannerView(viewModel: shell.banner)
      // A phone whose account moved to another one is blocked until it is erased (close 4001)
      if shell.superseded.isSuperseded {
        SupersededScreen(viewModel: shell.superseded)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if shell.updateRequired.showsFullScreen {
        UpdateRequiredScreen(viewModel: shell.updateRequired)
      } else {
        if shell.updateRequired.showsReadOnlyStrip && shell.router.isPastOnboarding {
          UpdateReadOnlyBanner(
            offersUpdate: shell.updateRequired.offersUpdate,
            onUpdate: shell.updateRequired.onUpdateClicked)
        }
        // The rest of the app-wide bars, over the signed-in app only
        if shell.router.isPastOnboarding, let root = shell.router.stack?.entries.first,
          let lowSpace = shell.lowSpaceBannerViewModel(root),
          let update = shell.updateBannerViewModel(root),
          let subscription = shell.subscriptionBannerViewModel(root),
          let plansBack = shell.plansBackBannerViewModel(root)
        {
          AppTopBars(
            lowSpaceBannerViewModel: lowSpace, updateBannerViewModel: update,
            subscriptionBannerViewModel: subscription, plansBackBannerViewModel: plansBack,
            onOpenStorage: { shell.container.navigationHandler.send(ScreenNavigation.storage) },
            onOpenSubscription: { shell.container.openPaywall(.settings) })
        }
        MainNavigationView(shell: shell, router: shell.router)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    // The app is blurred behind the warning, as behind every modal, and the warning's own scrim
    // dims it.
    .modalBlur(blurred == .app || standardOffer != nil || !relinkDevices.isEmpty)
    .overlay {
      if let offer = standardOffer {
        StandardOfferSheet(
          offer: offer, onShown: shell.standardOffer.onShown,
          onKeepWaiting: shell.standardOffer.onKeepWaiting,
          onSwitch: shell.standardOffer.onSwitchToStandard,
          onOpenSettings: shell.standardOffer.onOpenSettings)
      }
    }
    .overlay {
      if !relinkDevices.isEmpty {
        RelinkSheet(
          devices: relinkDevices, onShown: shell.relink.onShown, onUnlink: shell.relink.onUnlink,
          onKeep: shell.relink.onKeep, onDismiss: shell.relink.onDismiss)
      }
    }
    .pinStepUp(shell.relink.stepUp)
    .onChange(of: relinkDevices.isEmpty) { _, isGone in
      if isGone { shell.relink.stepUp.dismiss() }
    }
    .overlay {
      if let warning = shell.securityWarning.warningToShow,
        let finding = shell.securityWarning.pendingFindings.first
      {
        SecurityWarningDialog(
          securityState: warning,
          finding: finding,
          onAcknowledge: { shell.securityWarning.acknowledgeSecurityRisk(finding) },
          onDismiss: { shell.securityWarning.dismissSecurityWarning() },
          // Android finishes the activity; an iOS app cannot close itself, so a high-risk
          // warning has no button and stays until the user leaves the app (see parity.md,
          // Platform differences).
          onExitApp: nil
        )
        // A new window for the next finding, scrolled to its top
        .id(finding)
      }
    }
    .overlay {
      if showsCall {
        CallScreen(
          model: call,
          pin: {
            AnyView(
              LoginView(
                viewModel: callPin,
                onUpdate: shell.openUpdate,
                onLoginSuccess: { call.pinSucceeded() }))
          })
      }
    }
    .overlay {
      if showsGroupCall { GroupCallScreen(model: groupCall) }
    }
    .overlay(alignment: .top) {
      GroupCallRingBanner(model: groupRing) {
        Task { await groupRing.join() }
      }
    }
    .modalBlur(blurred == .appAndCalls)
    .background(theme.colorScheme.background.color.ignoresSafeArea())
    .overlay {
      if let callId = groupRing.ipWarningCallId {
        GroupConfirmationModal(
          texts: .callIpAnswer,
          onConfirm: { Task { await groupRing.confirmIpWarning(of: callId) } },
          onDismiss: { Task { await groupRing.cancelIpWarning() } }
        )
        .id(callId)
      }
    }
    .preferredColorScheme(showsCall || showsGroupCall ? .dark : nil)
    .onChange(of: showsCall || showsGroupCall) { _, shown in NyxAppDelegate.lockPortrait(shown) }
    .onChange(of: callDisplay, initial: true) { _, display in display.apply() }
    .onChange(of: showsCall || showsGroupCall || groupRing.offer != nil, initial: true) { _, isUp in
      shell.notifier.isCallUp = isUp
    }
    .onChange(of: checkedCall, initial: true) { _, callID in
      guard let callID else { return }
      Task { await shell.container.callMicrophone.check(callID: callID) }
    }
    .task { await call.observe() }
    .task { await answerAtTheResume() }
    .task { await groupCall.observe() }
    .task { await groupRing.observe() }
    .task {
      for await failure in shell.container.groupCallAnswer.failures.read() {
        shell.notifier.show(Notice(tone: .error, title: GroupCallText.failure(failure)))
      }
    }
    .task {
      for await _ in shell.container.presenceCheck.uncountedUnlocks.read() {
        shell.notifier.show(
          Notice(
            tone: .error, title: L10n.string(.presenceUnlockNotCounted), showsOverCalls: true))
      }
    }
    .task {
      for await isLocked in shell.container.authenticationStateManager.observeIsLocked() {
        shell.notifier.isLocked = isLocked
      }
    }
    .task { await shell.banner.collectStatus() }
    .task { await shell.standardOffer.observe() }
    .task { await shell.relink.observe() }
    .task { await shell.standardReturn.observe() }
    .task { await shell.superseded.observe() }
    .task { await shell.updateRequired.observe() }
    .onAppear {
      shell.start()
      shell.securityWarning.checkSecurity()
    }
    .onChange(of: scenePhase, initial: true) { _, phase in
      if phase == .active { shell.sceneBecameActive() }
      if phase == .background {
        call.leftScreen()
        groupCall.leftScreen()
      } else {
        call.cameOnScreen()
      }
    }
    // The attachment pictures' loader and the export launcher of every screen: the app's one
    // of each, over the objects the lock's cleanup empties
    .environment(\.attachmentImageLoader, shell.container.attachmentImageLoader)
    .environment(\.attachmentExportLauncher, shell.container.attachmentExportLauncher)
    // The one policy the keyboards of other apps are answered with, which the composers that must
    // not show their text to one take their blocks from
    .environment(\.thirdPartyKeyboardPolicy, shell.container.thirdPartyKeyboardPolicy)
    // What loads an avatar or an organisation logo: the mediator's origin alone
    .environment(\.remoteImageLoader, shell.container.remoteImageLoader)
    // An invite link from another app: a Universal Link arrives as a URL and as a browsing
    // activity, and the entry drops the repeat. One tapped inside the app takes the same way,
    // since the system would not hand it back
    .onOpenURL { shell.inviteLinks.open($0) }
    .environment(
      \.openURL,
      OpenURLAction { url in
        guard InviteLinkEntry.routesIntoApp(url) else { return .systemAction }
        shell.inviteLinks.open(url)
        return .handled
      }
    )
    .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { shell.inviteLinks.open($0.webpageURL) }
    .inAppNotices(shell.notifier)
    .task { await screenSecurity.observe() }
    .privacyCover(isEnabled: screenSecurity.isEnabled)
  }
}

/// The banner slot at the top of the app: Android's `AppContent` banners with their precedence.
struct AppBannerView: View {
  let viewModel: AppBannerViewModel

  var body: some View {
    switch viewModel.banner {
    case .connection(let strip):
      WhistleBanner(message: L10n.string(strip.messageKey)) {
        if strip.offersTorSettings {
          WhistleBannerAction(
            label: L10n.string(.torForAllBannerAction), onClick: viewModel.onOpenTorSettings)
        }
      }
    case .clockFault:
      ClockFaultBanner()
    case nil:
      EmptyView()
    }
  }
}

/// The back stack and the app-wide modals above it.
///
/// Nothing shows until the start destination is known. The stack's bottom entry is the root of a
/// `NavigationStack`, and the entries above it its path; each screen draws its own header, so the
/// system's navigation bar is hidden. The modals draw over every screen past onboarding and the
/// lock, as they name people, and blur the screens behind them; one that is open when the app
/// locks comes back after the PIN. The modal host's confirmations show as a notice while the
/// scene is active.
struct MainNavigationView: View {
  let shell: AppShell
  @Bindable var router: AppRouter

  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.nyxTheme) private var theme
  @Environment(\.inAppNotifier) private var notifier

  var body: some View {
    let modals = shell.globalModalManager
    let isPastOnboarding = router.isPastOnboarding
    let verifyLink =
      isPastOnboarding ? router.stack?.current.flatMap(shell.verifyLinkViewModel) : nil
    let isVerifyLinkVisible = verifyLink.map { $0.state != .idle } ?? false
    let isAnyGlobalModalVisible =
      isVerifyLinkVisible || shell.inviteQuestion != nil
      || (isPastOnboarding && modals.isAnyModalVisible)
    ZStack {
      if shell.navigationViewModel.startFailed { AppStartFailedView() }
      if let root = router.stack?.entries.first {
        NavigationStack(path: $router.path) {
          DestinationView(shell: shell, entry: root)
            .id(root.id)
            .navigationDestination(for: BackStackEntry.self) { entry in
              DestinationView(shell: shell, entry: entry)
            }
        }
        .background(theme.colorScheme.background.color.ignoresSafeArea())
        .blur(radius: isAnyGlobalModalVisible ? ModalBlur.hazeRadius : 0)

        if isPastOnboarding { GlobalModalsView(manager: modals) }

        // An invite link opened from outside, or read from a QR code, asks "Add <name>?" over
        // whatever screen is up, past the PIN only
        if isPastOnboarding, let root = router.stack?.entries.first,
          let flow = shell.inviteLinkFlowViewModel(root)
        {
          InviteLinkHost(
            link: shell.inviteQuestion, flow: flow, confirmation: shell.inviteConfirmation,
            isAppLocked: shell.isAppLocked,
            showInviteModal: { name, onInvite in
              modals.showQrScanInviteModal(contactName: name, onInvite: onInvite)
            },
            onInviteSent: { modals.showTransientMessage(.qrScanInviteSent) },
            onError: { shell.container.qrErrorProvider.showQrError(.resource($0.messageKey)) })
        }

        // A verification link opened from outside asks before it verifies, past the PIN only
        if let top = router.stack?.current, let verifyLink {
          VerifyLinkSheet(viewModel: verifyLink)
            .id(top.id)
        }
      }
    }
    // A waiting share opens its picker once the user is past the PIN, and again when the screen on
    // top changes under them
    .onChange(of: router.stack?.current?.id, initial: true) {
      shell.openShareTargetIfNeeded()
    }
    // RESUMED in Android: a confirmation raised while the app is away is dropped rather than
    // shown late.
    .task(id: scenePhase == .active) {
      guard scenePhase == .active else { return }
      for await message in modals.transientMessages() {
        notifier?.show(message)
      }
    }
    // A chat deleted with the box ticked: the other side was asked to erase its copy
    .task(id: scenePhase == .active) {
      guard scenePhase == .active else { return }
      for await name in modals.deleteAsked() {
        notifier?.show(
          Notice(
            tone: .success, title: L10n.string(.deleteBothSidesAskedToErase, name),
            isPastPinOnly: true))
      }
    }
  }
}

/// The app-wide modals, in Android's order: invite, accept invitation, create group, join group.
struct GlobalModalsView: View {
  let manager: GlobalModalManager

  var body: some View {
    let invite = manager.inviteModalState
    if invite.isVisible {
      InviteConnectionModal(
        contactName: invite.contactName,
        isLoading: invite.isLoading,
        error: invite.error,
        errorAttempts: invite.errorAttempts,
        onContactNameChange: { manager.updateContactName($0) },
        onCancel: { manager.hideInviteModal() },
        onInvite: { manager.generateInviteQrCode() })
    }

    if manager.chatsDamagedVisible {
      InfoModal(
        isVisible: true,
        title: L10n.string(.chatsDamagedTitle),
        message: L10n.string(.chatsDamaged),
        primaryButtonText: L10n.string(.modalIUnderstand),
        onPrimaryClick: { manager.hideChatsDamagedModal() },
        onDismiss: { manager.hideChatsDamagedModal() })
    }

    let contactExists = manager.contactExistsModalState
    // Unlogged on purpose, like the accept sheet: the name is a contact's.
    if contactExists.isVisible {
      InfoModal(
        isVisible: true,
        title: L10n.string(.contactExistsTitle),
        message: L10n.string(.contactExistsMessage, contactExists.contactName),
        primaryButtonText: L10n.string(.contactExistsOpenChat),
        secondaryButtonText: contactExists.canVerify
          ? L10n.string(.contactExistsVerifiedInPerson) : L10n.string(.buttonClose),
        onPrimaryClick: { manager.openExistingChat() },
        onSecondaryClick: {
          if contactExists.canVerify {
            manager.confirmVerifiedInPerson()
          } else {
            manager.hideContactExistsModal()
          }
        },
        onDismiss: { manager.hideContactExistsModal() },
        icon: .userCheck,
        iconUsesContentColor: true)
    }

    let accept = manager.acceptInvitationModalState
    // Unlogged on purpose: the invitation carries the inviter's name and DID.
    if accept.isVisible, let invitation = accept.invitation {
      AcceptInvitationModal(
        contactName: invitation.senderName,
        note: invitation.note,
        fromCode: invitation.fromCode,
        isLoading: accept.isLoading,
        error: accept.error,
        onIgnore: { manager.ignoreInvitation() },
        onAccept: { manager.acceptInvitation() })
    }

    let createGroup = manager.createGroupModalState
    if createGroup.isVisible {
      CreateGroupModal(
        groupName: createGroup.groupName,
        profileInitials: createGroup.profileInitials,
        picture: createGroup.pictureJpeg,
        isLoading: createGroup.isLoading,
        error: createGroup.error,
        onGroupNameChange: { manager.updateGroupName($0) },
        onPictureChosen: { photo in
          Task {
            if let jpeg = await Task.detached(operation: { AvatarMaker().avatar(of: photo) }).value
            {
              manager.updateGroupPicture(jpeg)
            }
          }
        },
        onCancel: { manager.hideCreateGroupModal() },
        onCreate: { manager.createGroup() })
    }

    let groupInvite = manager.groupInviteModalState
    if groupInvite.isVisible, let invite = groupInvite.invite {
      GroupInviteModal(
        inviterName: invite.shownInviterName,
        groupName: invite.groupName,
        groupId: invite.groupId,
        isLoading: groupInvite.isLoading,
        error: groupInvite.error,
        onIgnore: { manager.rejectGroupInvite() },
        onDismiss: { manager.dismissGroupInvite() },
        // The name shared with the group is resolved inside the use case.
        onJoin: { manager.acceptGroupInvite() })
    }
  }
}

/// What the app shows in a process that made no shell, the Keychain an earlier install left not
/// emptied (`NyxAppDelegate`), and while the start check cannot tell whether the phone has an
/// account (`NavigationViewModel.startFailed`): the generic error over the background, and nothing
/// to tap, so no screen sets anything up. The next launch tries the reset again, and the next return
/// to the foreground the check.
public struct AppStartFailedView: View {
  @Environment(\.nyxTheme) private var theme

  public init() {}

  public var body: some View {
    Text(L10n.string(.errorGeneralSomethingWrong))
      .nyxTextStyle(NyxTypography.bodyLarge)
      .foregroundStyle(theme.colorScheme.onBackground)
      .multilineTextAlignment(.center)
      .padding(.horizontal, NyxDimensions.paddingXLarge)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(theme.colorScheme.background.color.ignoresSafeArea())
      .privacyCover()
      .nyxTheme()
  }
}
