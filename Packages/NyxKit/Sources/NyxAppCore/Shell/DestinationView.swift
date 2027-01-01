import FeatureAttachmentViewer
import FeatureBackup
import FeatureChat
import FeatureChats
import FeatureContacts
import FeatureGroups
import FeatureLock
import FeatureOnboarding
import FeatureSettings
import FeatureWhistles
import NyxDesignSystem
import NyxDomain
import SwiftUI

/// The screen of one back stack entry, with its view models from the shell and its navigation
/// sent to the app's `NavigationHandler`: the `composable(...)` blocks of nyx-android's
/// `MainNavigation`.
struct DestinationView: View {
  @Environment(\.nyxTheme) private var theme
  let shell: AppShell
  let entry: BackStackEntry

  var body: some View {
    content
      .toolbar(.hidden, for: .navigationBar)
  }

  @ViewBuilder private var content: some View {
    switch entry.destination {
    case .welcome:
      WelcomeScreen(
        viewModel: shell.welcomeViewModel(entry),
        restoreViewModel: shell.welcomeRestoreViewModel(entry),
        onNavigate: { send(ScreenNavigation.welcome($0)) })
    case .pinCodeSetUp:
      PinSetupScreen(
        viewModel: shell.pinSetupViewModel(entry),
        onPinSaved: {
          send(ScreenNavigation.pinSaved(shell.postPinRouteViewModel().nextRoute()))
        },
        onBack: { send(ScreenNavigation.back) })
    case .privacyLevelSetup:
      PrivacyLevelSetupScreen(
        viewModel: shell.privacyLevelSetupViewModel(),
        onContinue: { send(ScreenNavigation.privacyLevelDone($0)) })
    case .appearanceSetup:
      AppearanceSetupScreen(
        viewModel: shell.appearanceViewModel(),
        onContinue: { send(ScreenNavigation.appearanceDone) })
    case .biometrics:
      BiometricsScreen(
        viewModel: shell.biometricsViewModel(entry),
        onSetupComplete: { send(ScreenNavigation.biometricsDone) })
    case .aboutYou:
      AboutYouScreen(
        viewModel: shell.aboutYouViewModel(entry),
        onSetupComplete: endSetup,
        onSessionStartFailed: { send(ScreenNavigation.setupSessionFailed) })
    case .login:
      LoginView(
        viewModel: shell.logInViewModel(entry),
        onUpdate: shell.openUpdate,
        onLoginSuccess: {
          if shell.isJoinMarked {
            send(ScreenNavigation.joinPending)
          } else {
            send(ScreenNavigation.loginSucceeded)
            if let work = shell.workToResume { send(work) }
          }
        })
    case .home:
      MainTabView(shell: shell, entry: entry)
    case .chat(let conversationId, let messageId):
      if let viewModel = shell.chatViewModel(entry, conversationId: conversationId) {
        ChatScreen(
          viewModel: viewModel, scrollToMessageId: messageId,
          slots: shell.chatScreenSlots(
            viewModel, contactInfo: shell.contactInfoSlot(entry, conversationId: conversationId)),
          attachmentPicking: shell.attachmentPicking(entry),
          microphone: shell.microphonePermission,
          selection: shell.chatSelection(entry, conversationId: conversationId),
          doubleTap: shell.container.doubleTapStore,
          messageTextSize: shell.container.messageTextSizeStore,
          calls: shell.container.callsService,
          groupCalls: shell.container.groupCallsService,
          needsSubscription: { [subscription = shell.container.subscription] in
            await subscription.status().isGated
          },
          observeTorForAll: { [routes = shell.container.mediatorRouteRepository] in
            routes.torForAll()
          },
          viewerRequests: shell.viewerChatRequests,
          onNewGroup: { shell.createGroup(name: $0, sameMembersAs: $1) },
          onEvent: { event in
            guard case .openSubscription(let reason) = event else {
              send(ScreenNavigation.chat(event))
              return
            }
            Task {
              shell.container.paywallRequests.setPending(
                await shell.container.paywallReason(reason))
              send(ScreenNavigation.chat(event))
            }
          })
      } else {
        unavailable
      }
    case .shareTarget:
      if let viewModel = shell.shareTargetViewModel(entry) {
        ShareTargetScreen(
          viewModel: viewModel, onEvent: { send(ScreenNavigation.shareTarget($0)) })
      } else {
        unavailable
      }
    case .newContact:
      newContact
    case .changePin:
      ChangePinScreen(
        viewModel: shell.changePinViewModel(entry),
        onBack: { send(ScreenNavigation.back) },
        onCompleted: { send(ScreenNavigation.back) })
    case .duressPin:
      DuressPinScreen(
        viewModel: shell.duressPinViewModel(entry),
        onBack: { send(ScreenNavigation.back) })
    case .subscription:
      SubscriptionScreen(
        viewModel: shell.subscriptionViewModel(entry),
        redeemCode: shell.redeemCodeViewModel(entry),
        onBack: { send(ScreenNavigation.back) })
    case .setupSubscription:
      SubscriptionScreen(
        viewModel: shell.subscriptionViewModel(entry, reason: .setup),
        redeemCode: shell.redeemCodeViewModel(entry),
        onBack: { send(ScreenNavigation.setupOfferDone) })
    case .familyCodes:
      FamilyCodesScreen(
        viewModel: shell.familyCodesViewModel(entry),
        onBack: { send(ScreenNavigation.back) })
    case .presence:
      PresenceCheckScreen(
        viewModel: shell.presenceCheckViewModel(entry),
        onBack: { send(ScreenNavigation.back) })
    case .deleteAccount:
      DeleteAccountScreen(
        viewModel: shell.deleteAccountViewModel(entry),
        onBack: { send(ScreenNavigation.back) })
    case .hiddenCode:
      if let viewModel = shell.hiddenCodeViewModel(entry) {
        HiddenCodeScreen(viewModel: viewModel, onBack: { send(ScreenNavigation.back) })
      } else {
        unavailable
      }
    case .hiddenChats:
      if let viewModel = shell.hiddenChatsViewModel(entry) {
        HiddenChatsScreen(
          viewModel: viewModel,
          onOpenChat: { send(ScreenNavigation.hiddenChatOpened($0)) },
          onClose: { send(ScreenNavigation.hiddenChatsClosed) })
      } else {
        unavailable
      }
    case .archivedChats, .archivedWhistles:
      if let viewModel = shell.archivedChatsViewModel(
        entry, whistles: entry.destination == .archivedWhistles)
      {
        ArchivedChatsScreen(
          viewModel: viewModel,
          onOpenChat: { send(ScreenNavigation.openChat($0)) },
          onBack: { send(ScreenNavigation.back) })
      } else {
        unavailable
      }
    case .torSettings:
      TorSettingsScreen(
        viewModel: shell.torSettingsViewModel(entry), onBack: { send(ScreenNavigation.back) },
        onOpenAdvanced: { send(ScreenNavigation.torAdvanced) })
    case .torAdvanced:
      if let viewModel = shell.torAdvancedViewModel(entry) {
        TorAdvancedScreen(viewModel: viewModel, onBack: { send(ScreenNavigation.back) })
      } else {
        unavailable
      }
    case .backupCreate:
      CreateBackupScreen(
        viewModel: shell.createBackupViewModel(entry),
        makeOutput: { shell.backupOutput(fileName: $0) },
        onBack: { send(ScreenNavigation.back) })
    case .transferSend:
      if let viewModel = shell.sendTransferViewModel(entry) {
        SendTransferScreen(
          viewModel: viewModel,
          onBack: { send(ScreenNavigation.back) },
          onUseFile: { send(ScreenNavigation.useFileInsteadOfTransfer) })
      } else {
        unavailable
      }
    case .restoreFile:
      RestoreFileScreen(
        viewModel: shell.restoreFileViewModel(entry),
        makeInput: { FileBackupInput(url: $0) },
        onHome: endSetup,
        onWelcome: { send(ScreenNavigation.restoreFailed) })
    case .restoreTransfer:
      RestoreTransferScreen(
        viewModel: shell.restoreTransferViewModel(entry),
        camera: shell.qrCodeCamera(entry),
        onHome: endSetup,
        onWelcome: { send(ScreenNavigation.restoreFailed) })
    case .linkJoin:
      LinkJoinScreen(
        viewModel: shell.linkJoinViewModel(entry),
        onHome: { send(ScreenNavigation.restoreDone) },
        onWelcome: { send(ScreenNavigation.restoreFailed) })
    case .linkedDevices:
      if let viewModel = shell.linkedDevicesViewModel(entry) {
        LinkedDevicesScreen(
          viewModel: viewModel, camera: shell.qrCodeCamera(entry), isAppLocked: shell.isAppLocked,
          onBack: { send(ScreenNavigation.back) })
      } else {
        unavailable
      }
    case .storage:
      if let viewModel = shell.storageViewModel(entry) {
        StorageScreen(
          viewModel: viewModel,
          onBack: { send(ScreenNavigation.back) },
          onOpenChat: { send(ScreenNavigation.storageChat($0)) })
      } else {
        unavailable
      }
    case .licences:
      LicencesScreen(blocks: AppLicences.blocks, onBack: { send(ScreenNavigation.back) })
    case .diagnostics:
      DiagnosticsScreen(
        viewModel: shell.diagnosticsViewModel(entry), onBack: { send(ScreenNavigation.back) })
    case .storageChat(let conversationId):
      if let viewModel = shell.storageChatViewModel(entry, conversationId: conversationId) {
        StorageChatScreen(viewModel: viewModel, onBack: { send(ScreenNavigation.back) })
      } else {
        unavailable
      }
    case .groupMembers(let groupId, let sameMembersAs):
      if let viewModel = shell.groupMembersViewModel(
        entry, groupId: groupId, sameMembersAs: sameMembersAs)
      {
        GroupMembersScreen(
          viewModel: viewModel, onEvent: { send(ScreenNavigation.groupMembers($0)) })
      } else {
        unavailable
      }
    case .orgDirectory:
      OrgDirectoryScreen(
        viewModel: shell.orgDirectoryViewModel(entry),
        onOpenOrganization: { send(ScreenNavigation.orgDetail($0)) },
        onBack: { send(ScreenNavigation.back) })
    case .orgDetail(let orgId):
      OrgDetailScreen(
        viewModel: shell.orgDetailViewModel(entry, orgId: orgId),
        onStartWhistle: { send(ScreenNavigation.startWhistle($0)) },
        onBack: { send(ScreenNavigation.back) })
    case .startWhistle(let orgId):
      if let viewModel = shell.startWhistleViewModel(entry, orgId: orgId) {
        StartWhistleScreen(
          viewModel: viewModel,
          onWhistleOpened: { send(ScreenNavigation.whistleOpened($0)) },
          onBack: { send(ScreenNavigation.back) })
      } else {
        unavailable
      }
    case .conversationMedia(let conversationId):
      if let viewModel = shell.conversationMediaViewModel(entry, conversationId: conversationId) {
        ConversationMediaScreen(
          viewModel: viewModel, isAppLocked: shell.isAppLocked,
          observeTorForAll: { [routes = shell.container.mediatorRouteRepository] in
            routes.torForAll()
          },
          onEvent: { send(ScreenNavigation.conversationMedia($0)) })
      } else {
        unavailable
      }
    case .callInfo(let conversationId):
      if let viewModel = shell.callInfoViewModel(entry, conversationId: conversationId) {
        CallInfoScreen(
          viewModel: viewModel,
          onOpenChat: { send(ScreenNavigation.openChat($0)) },
          onBack: { send(ScreenNavigation.back) })
      } else {
        unavailable
      }
    case .attachmentViewer(let conversationId, let attachmentId, let origin):
      if let viewModel = shell.attachmentViewerViewModel(
        entry, conversationId: conversationId, attachmentId: attachmentId, origin: origin)
      {
        let reactions = shell.viewerReactions(entry, conversationId: conversationId)
        AttachmentViewerScreen(
          viewModel: viewModel, isAppLocked: shell.isAppLocked,
          onEvent: { send(ScreenNavigation.attachmentViewer($0)) },
          forwardSheet: shell.viewerForwardSheet(entry, conversationId: conversationId),
          reactionBar: reactions.map { reactions in
            { reactions.bar(messageId: $0, ownDid: $1, onMore: $2) }
          },
          reactionPicker: reactions.map { reactions in
            { reactions.picker(messageId: $0, ownDid: $1, onDismiss: $2) }
          })
      } else {
        unavailable
      }
    }
  }

  @ViewBuilder private var newContact: some View {
    if let viewModel = shell.newContactViewModel(entry),
      let qrScan = shell.qrScanViewModel(entry),
      let qrGenerate = shell.qrGenerateViewModel(entry)
    {
      let modals = shell.globalModalManager
      NewContactScreen(
        viewModel: viewModel,
        qrScanViewModel: qrScan,
        qrGenerateViewModel: qrGenerate,
        camera: shell.qrCodeCamera(entry),
        isAppLocked: shell.isAppLocked,
        isAnyModalVisible: modals.inviteModalState.isVisible
          || modals.acceptInvitationModalState.isVisible
          || modals.contactExistsModalState.isVisible
          || shell.inviteConfirmation.isAsking,
        showInviteModal: { name, onInvite in
          modals.showQrScanInviteModal(contactName: name, onInvite: onInvite)
        },
        onInviteSent: { modals.showTransientMessage(.qrScanInviteSent) },
        onBack: { send(ScreenNavigation.back) },
        onOpenChat: { send(ScreenNavigation.openChat($0)) })
    } else {
      unavailable
    }
  }

  /// A screen whose view model could not be built: the background alone.
  private var unavailable: some View {
    theme.colors.background.color.ignoresSafeArea()
  }

  /// Setup or a restore is complete. The subscription step opens only for a person it has an offer
  /// for, decided here, so that it never flashes by on the way to Home.
  private func endSetup() {
    Task {
      let offer = SetupOffer(
        preferences: shell.container.autoDownloadPreferences,
        subscription: shell.container.subscription)
      let isStep = await offer.isSetupStep()
      // The app may have locked meanwhile: the login on top is not to be replaced
      guard shell.router.stack?.current?.id == entry.id else { return }
      send(isStep ? ScreenNavigation.setupCompleted : ScreenNavigation.setupOfferDone)
    }
  }

  private func send(_ event: NavigationEvent) {
    shell.container.navigationHandler.send(event)
  }
}
