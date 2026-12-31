import FeatureChat
import FeatureChats
import FeatureSettings
import FeatureWhistles
import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// The main screen past the PIN: nyx-android's `MainScreen`, the four tabs under the tab bar.
///
/// The tab starts at Chats each time the main screen is made and stays while it lives, as
/// Android's `rememberSaveable` keeps it through a recreation in the process. A notification tap
/// asks for its tab (`NotificationRouteHandler`). Each time a tab is on screen, the main screen on
/// top, the scene active and the session open, its notifications are cleared
/// (`MainViewModel.onTabShown`), so a return from a conversation or from another app counts again.
/// The view model, the unread count and the tabs over the session come once the session is open
/// (`AppShell.isSessionOpen`); the bar and the tabs that need no session draw before. The tabs
/// draw behind the translucent tab bar and are handed its height for their bottom spacing; a modal of a tab or of
/// the app blurs the bar with them.
struct MainTabView: View {
  let shell: AppShell
  let entry: BackStackEntry

  /// The tab the main screen opens on: Chats.
  static let initialTab: BottomNavItem = .chats

  @State private var currentScreen: BottomNavItem = initialTab
  @State private var isModalActive = false
  @State private var isSelectingCalls = false
  @State private var barHeight = NyxDimensions.bottomNavHeight
  @State private var mainReplaced = false
  @State private var confirmingUnlink = false
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.openURL) private var openURL

  /// What clears a tab's notifications when it changes: the tab, and whether it is on screen.
  private struct TabShown: Equatable {
    let tab: BottomNavItem
    let isOnScreen: Bool
  }

  var body: some View {
    let modals = shell.globalModalManager
    let combinedModalActive =
      isModalActive || modals.inviteModalState.isVisible
      || modals.acceptInvitationModalState.isVisible || modals.contactExistsModalState.isVisible
    let mainViewModel = shell.mainViewModel(entry)
    let storageWorkViewModel = shell.storageWorkViewModel(entry)
    let isOnTop = shell.router.stack?.current?.id == entry.id
    ZStack(alignment: .bottom) {
      tab
        .id(L10n.language)
        .frame(maxWidth: .infinity, maxHeight: .infinity)

      if !(isSelectingCalls && currentScreen == .calls) {
        BottomNavigation(
          currentScreen: currentScreen,
          onNavigate: { currentScreen = $0 },
          badgeCount: mainViewModel?.unreadCount ?? 0,
          isModalActive: combinedModalActive
        )
        .id(L10n.language)
        .onGeometryChange(for: CGFloat.self) {
          $0.size.height
        } action: {
          barHeight = $0
        }
      }
    }
    .task(id: mainViewModel.map(ObjectIdentifier.init)) {
      await mainViewModel?.collectUnreadCount()
    }
    // The first time the signed-in shell opens: schedules the daily storage work, and runs the
    // auto-delete pass that is due. Later shells confirm it.
    .task(id: storageWorkViewModel.map(ObjectIdentifier.init)) {
      storageWorkViewModel?.start()
    }
    // A tap on the backup reminder opens Create backup once the PIN is past: the request waits in
    // the store until the session is open, and is taken once.
    .task(id: shell.isSessionOpen) {
      guard shell.isSessionOpen else { return }
      await shell.openBackupWhenRequested()
    }
    // A person whose setup ended before plans were drawn is offered them once, without waiting for
    // the mediator: an unknown `enforce` counts as enforced. The notification permission is asked
    // for after it, never over it
    .task(id: shell.isSessionOpen && isOnTop) {
      guard shell.isSessionOpen && isOnTop else { return }
      let offer = SetupOffer(
        preferences: shell.container.autoDownloadPreferences,
        subscription: shell.container.subscription)
      let opens = await offer.shouldOpen()
      guard !Task.isCancelled else { return }
      if opens {
        shell.container.openPaywall(.arrival)
      } else {
        shell.container.authenticationStateManager.onHomeShown()
      }
    }
    // A linked device whose main device got a new identity key takes nothing from it until the
    // person confirms or unlinks (navia's `docs/protocol.md`, 7.6)
    .task(id: shell.isSessionOpen) {
      guard shell.isSessionOpen else { return }
      while !Task.isCancelled {
        mainReplaced = await shell.container.mainReplacement.isPending()
        try? await Task.sleep(for: .seconds(3))
      }
    }
    .alert(
      L10n.string(.mainReplacedTitle),
      isPresented: Binding(get: { mainReplaced && !confirmingUnlink }, set: { _ in })
    ) {
      Button(L10n.string(.mainReplacedConfirm)) {
        Task {
          await shell.container.mainReplacement.confirm()
          mainReplaced = await shell.container.mainReplacement.isPending()
        }
      }
      Button(L10n.string(.mainReplacedUnlink), role: .destructive) { confirmingUnlink = true }
    } message: {
      Text(L10n.string(.mainReplacedMessage))
    }
    .alert(
      L10n.string(.mainReplacedUnlinkTitle),
      isPresented: Binding(get: { mainReplaced && confirmingUnlink }, set: { _ in })
    ) {
      Button(L10n.string(.mainReplacedUnlinkAction), role: .destructive) {
        Task { await shell.container.mainReplacement.unlink() }
      }
      Button(L10n.string(.buttonCancel), role: .cancel) { confirmingUnlink = false }
    } message: {
      Text(L10n.string(.mainReplacedUnlinkMessage))
    }
    // A control frame the mediator refused for want of a token (a first contact) asks for the
    // paywall; once for a session, so a retried frame does not bring it back
    .task(id: shell.isSessionOpen) {
      guard shell.isSessionOpen else { return }
      var shown = false
      for await reason in shell.container.paywallRequests.requests() {
        guard !shown, await shell.container.subscription.status().answersRefusal else { continue }
        shown = true
        shell.container.openPaywall(reason)
      }
    }
    // A tap on the reminder of a note opens the note's chat at the note, once the PIN is past,
    // unless the chat is hidden or gone by then: a hidden chat opens only by the secret code
    .onChange(of: shell.notificationRouteHandler.reminderRequest, initial: true) {
      if let target = shell.notificationRouteHandler.takeReminderRequest() {
        Task {
          guard await shell.canOpenReminderChat(target.conversationId) else { return }
          send(
            ScreenNavigation.openChatAtMessage(target.conversationId, messageId: target.messageId))
        }
      }
    }
    // A tap on the wake alert of the phone's one chat opens it once the PIN is past, unless it is
    // hidden or gone by then
    .onChange(of: shell.notificationRouteHandler.chatRequest, initial: true) {
      if let chat = shell.notificationRouteHandler.takeChatRequest() {
        Task {
          guard await shell.canOpenReminderChat(chat) else { return }
          send(ScreenNavigation.openChat(chat))
        }
      }
    }
    // A tap on the generic "New message" names no chat: once the PIN is past and the message is in,
    // the chat with the one unread message opens, otherwise the chat list stays
    .onChange(of: shell.notificationRouteHandler.unreadRequest, initial: true) {
      if shell.notificationRouteHandler.takeUnreadRequest() {
        Task {
          guard let chat = await shell.soleUnreadChat() else { return }
          send(ScreenNavigation.openChat(chat))
        }
      }
    }
    .onChange(of: shell.notificationRouteHandler.tabRequest, initial: true) {
      if let tab = shell.notificationRouteHandler.takeTabRequest() {
        currentScreen = tab
      }
    }
    .onChange(
      of: TabShown(
        tab: currentScreen,
        isOnScreen: isOnTop && scenePhase == .active && mainViewModel != nil),
      initial: true
    ) { _, shown in
      if shown.isOnScreen { mainViewModel?.onTabShown(shown.tab) }
    }
  }

  /// New group needs a subscription while the mediator enforces payment.
  private func createGroup() {
    Task {
      await PaywallGate(subscription: shell.container.subscription).pass(
        proceed: { shell.globalModalManager.showCreateGroupModal() },
        paywall: { shell.container.openPaywall(.group) })
    }
  }

  @ViewBuilder private var tab: some View {
    let onModalStateChanged: (Bool) -> Void = { isModalActive = $0 }
    switch currentScreen {
    case .chats:
      if let viewModel = shell.chatsViewModel(entry) {
        ChatsScreen(
          viewModel: viewModel,
          standardReturn: shell.standardReturn,
          bottomContentPadding: barHeight,
          onModalStateChanged: onModalStateChanged,
          onOpenChat: { send(ScreenNavigation.openChat($0)) },
          onOpenChatAtMessage: { send(ScreenNavigation.openChatAtMessage($0, messageId: $1)) },
          onNewContact: { send(ScreenNavigation.newContact) },
          onCreateGroup: createGroup,
          onOpenDirectory: { send(ScreenNavigation.orgDirectory) },
          onOpenHiddenChats: { send(ScreenNavigation.hiddenChats) },
          onOpenArchivedChats: { send(ScreenNavigation.archivedChats) })
      }
    case .whistles:
      if let viewModel = shell.whistlesViewModel(entry) {
        WhistlesScreen(
          viewModel: viewModel,
          bottomContentPadding: barHeight,
          onModalStateChanged: onModalStateChanged,
          onOpenChat: { send(ScreenNavigation.openChat($0)) },
          onOpenDirectory: { send(ScreenNavigation.orgDirectory) },
          onNewContact: { send(ScreenNavigation.newContact) },
          onCreateGroup: createGroup,
          onOpenArchivedWhistles: { send(ScreenNavigation.archivedWhistles) })
      }
    case .calls:
      CallsScreen(
        viewModel: shell.callsViewModel(entry), bottomContentPadding: barHeight,
        onOpenCallInfo: { send(ScreenNavigation.callInfo($0)) },
        onModalStateChanged: onModalStateChanged,
        onSelectionChanged: { isSelectingCalls = $0 })
    case .settings:
      SettingsScreen(
        viewModel: shell.settingsViewModel(entry),
        backupReminder: shell.backupReminderViewModel(entry),
        appearance: shell.appearanceViewModel(),
        redeemCode: shell.redeemCodeViewModel(entry),
        messageSample: { AnyView(MessageTextSizeSample(size: $0)) },
        bottomContentPadding: barHeight,
        onModalStateChanged: onModalStateChanged,
        onChangePin: { send(ScreenNavigation.changePin) },
        onDuressPin: { send(ScreenNavigation.duressPin) },
        onPresence: { send(ScreenNavigation.presence) },
        onSubscription: { send(ScreenNavigation.subscription) },
        onChangePlan: { [app = shell.container] in app.openPaywall(.change) },
        onFamilyCodes: { send(ScreenNavigation.familyCodes) },
        onSecretCode: { send(ScreenNavigation.hiddenCode) },
        onStorage: { send(ScreenNavigation.storage) },
        onTerms: openTerms,
        onCreateBackup: { send(ScreenNavigation.createBackup) },
        onTransfer: { send(ScreenNavigation.sendTransfer) },
        onLinkedDevices: { send(ScreenNavigation.linkedDevices) },
        onPrivacyLevel: { send(ScreenNavigation.torSettings) },
        onLicences: { send(ScreenNavigation.licences) },
        onDiagnostics: { send(ScreenNavigation.diagnostics) },
        onDeleteAccount: { send(ScreenNavigation.deleteAccount) })
    }
  }

  private func openTerms() {
    guard let url = TermsLink.url() else { return }
    openURL(url)
  }

  private func send(_ event: NavigationEvent) {
    shell.container.navigationHandler.send(event)
  }
}
