import CoreGraphics
import NyxCallProtocol
import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// What the chat screen draws through other streams' components, which the composition root hands
/// it: S12.9's whistle banner and close confirmation, and FeatureCamera's camera. Each one left nil
/// is left out of the screen, except the status banner, which draws its message as a plain line
/// (`ChatStatusBanner`); the app fills all three.
///
/// The closures capture the view model where they act on it, as Android's `ChatScreen` hands the
/// same view model's methods to these components.
public struct ChatScreenSlots {
  /// S12.9's `WhistleBanner`.
  public var statusBanner: ChatStatusBannerView?
  /// S12.9's `CloseWhistleConfirmationModal`, its Close and its dismissals going to the view
  /// model's `onCloseWhistleConfirmed()` and `onCloseWhistleDismissed()`. Drawn over the chat while
  /// `ChatUiState.showCloseWhistleConfirmation`.
  public var closeWhistleConfirmation: (@MainActor () -> AnyView)?
  /// FeatureCamera's `PhotoCaptureScreen`, over the whole chat while `ChatUiState.showCamera`.
  public var camera: (@MainActor () -> AnyView)?
  /// The photo editor (`PhotoEditorScreen`) over the whole chat while a pending photo is open in
  /// it (`ChatViewModel.editing`), given the bitmap, whether Done is saving, what Done hands back and
  /// what leaving does.
  public var photoEditor:
    (
      @MainActor (
        _ image: CGImage, _ isSaving: Bool, _ onDone: @escaping (CGImage) -> Void,
        _ onClose: @escaping () -> Void
      ) -> AnyView
    )?
  /// The contact sheet of a one-to-one chat, which closes itself through the closure it is given.
  /// Without it the menu has no Contact info entry.
  public var contactInfo: (@MainActor (_ onDismiss: @escaping () -> Void) -> AnyView)?

  public init(
    statusBanner: ChatStatusBannerView? = nil,
    closeWhistleConfirmation: (@MainActor () -> AnyView)? = nil,
    camera: (@MainActor () -> AnyView)? = nil,
    photoEditor: (
      @MainActor (
        _ image: CGImage, _ isSaving: Bool, _ onDone: @escaping (CGImage) -> Void,
        _ onClose: @escaping () -> Void
      ) -> AnyView
    )? = nil,
    contactInfo: (@MainActor (_ onDismiss: @escaping () -> Void) -> AnyView)? = nil
  ) {
    self.statusBanner = statusBanner
    self.closeWhistleConfirmation = closeWhistleConfirmation
    self.camera = camera
    self.photoEditor = photoEditor
    self.contactInfo = contactInfo
  }
}

/// One conversation.
///
/// The screen keeps the first view model it is given and starts it as it first appears
/// (`ChatViewModel.onAppear()`, Android's `init`). `scrollToMessageId` is the message the list
/// jumps to, wherever it sits in the history, and marks for a moment. The view model's navigation
/// goes to `onEvent`, where the composition root carries it out.
///
/// Its one-shot confirmations and refusals show as a notice while the app is in front, as Android
/// collects them only while the screen is `RESUMED`: one raised while away is dropped rather than
/// surfacing late.
///
/// The attach sheet's pickers come from `attachmentPicking`, and the mic's grant from
/// `microphone` (`MicrophoneGate`); attachment pictures decode through the environment's
/// `attachmentImageLoader`, and an export starts through its `attachmentExportLauncher`. Without
/// `attachmentPicking` the sheet's photo and file entries open nothing.
public struct ChatScreen: View {
  @Environment(\.nyxTheme) private var theme
  @State private var viewModel: ChatViewModel
  private let scrollToMessageId: String?
  private let slots: ChatScreenSlots
  private let attachmentPicking: (any AttachmentPicking)?
  private let selection: ChatSelection?
  private let doubleTapStore: DoubleTapStore?
  private let messageTextSizeStore: MessageTextSizeStore?
  private let viewerRequests: ViewerChatRequests?
  private let onEvent: @MainActor (ChatEvent) -> Void
  /// A new group named `name` that starts with the members of the group `sameMembersAs`.
  private let onNewGroup: @MainActor (_ name: String, _ sameMembersAs: String) -> Void

  @Environment(\.inAppNotifier) private var notifier
  /// The link a whistle thread asks about before it opens, while the question is up.
  @State private var linkToConfirm: String?
  /// The contact sheet, while it is up.
  @State private var showContactInfo = false
  /// Counts the links copied, for the haptic that goes with each.
  @State private var linkCopies = 0
  @State private var reactionPicks = 0
  /// The message the full emoji picker reacts to, while it is up.
  @State private var emojiPickerTarget: String?
  /// The message the sheet that asks how long to pin it is up for, and the one the banner offers to
  /// unpin, while each is up.
  @State private var pinSheetTarget: String?
  @State private var reminderSheetTarget: String?
  @State private var unpinTarget: String?
  @State private var microphoneGate: MicrophoneGate
  /// The picker the attach sheet opened, while it is up.
  @State private var pickerRequest: AttachmentPickerRequest?
  @FocusState private var isComposerFocused: Bool
  /// The app's calls, for the header's buttons; nil in a build with none.
  private let calls: (any CallsFacade)?
  /// The app's group calls, for a group's call entries and its "Call in progress" strip.
  private let groupCalls: (any GroupCallsFacade)?
  /// Whether the person has to subscribe before a call; nil in a build with no subscription.
  private let needsSubscription: (@Sendable () async -> Bool)?
  /// Whether all chats go through Tor, the current value first; nil in a build with no route.
  private let observeTorForAll: (@Sendable () -> AsyncStream<Bool>)?
  /// Links ask first over Tor, and until the route answers.
  @State private var torForAll: Bool
  @State private var callAvailability: CallAvailability = .notOffered
  /// False where this linked device offers no call, a group's included; the past calls stay.
  @State private var callsHere = true
  @State private var isPrivate = false
  @State private var callBlockedText: String?
  @State private var ipCall = CallIpPrompt()
  @State private var joinable: GroupCall?
  /// The group call this device is in, so its strip returns to it instead of joining.
  @State private var engagedCallId: String?
  @State private var ipGroupCall: GroupCallRequest?
  @State private var callEntries: [CallLogEntry] = []
  @State private var groupCallRows: [GroupCall] = []
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.openURL) private var openURL

  public init(
    viewModel: ChatViewModel,
    scrollToMessageId: String? = nil,
    slots: ChatScreenSlots = ChatScreenSlots(),
    attachmentPicking: (any AttachmentPicking)? = nil,
    microphone: (any MicrophonePermission)? = nil,
    selection: ChatSelection? = nil,
    doubleTap: DoubleTapStore? = nil,
    messageTextSize: MessageTextSizeStore? = nil,
    calls: (any CallsFacade)? = nil,
    groupCalls: (any GroupCallsFacade)? = nil,
    needsSubscription: (@Sendable () async -> Bool)? = nil,
    observeTorForAll: (@Sendable () -> AsyncStream<Bool>)? = nil,
    viewerRequests: ViewerChatRequests? = nil,
    onNewGroup: @escaping @MainActor (_ name: String, _ sameMembersAs: String) -> Void,
    onEvent: @escaping @MainActor (ChatEvent) -> Void
  ) {
    self.onNewGroup = onNewGroup
    self.calls = calls
    self.groupCalls = groupCalls
    self.needsSubscription = needsSubscription
    self.observeTorForAll = observeTorForAll
    _torForAll = State(initialValue: observeTorForAll != nil)
    self.viewerRequests = viewerRequests
    _viewModel = State(initialValue: viewModel)
    _microphoneGate = State(initialValue: MicrophoneGate(permission: microphone))
    self.scrollToMessageId = scrollToMessageId
    self.slots = slots
    self.attachmentPicking = attachmentPicking
    self.selection = selection
    self.doubleTapStore = doubleTap
    self.messageTextSizeStore = messageTextSize
    self.onEvent = onEvent
  }

  /// Whether the chat's content, the list, the header and the composer's glass together, is
  /// blurred behind a modal: any sheet or confirmation of the chat, or the export menu. A state
  /// flag in place of Android's Haze areas, which the chat registers on a state of their own per
  /// sheet (`chatHazeSources`) so that closing one redraws its blur away.
  static func isBlurredBehind(
    _ state: ChatUiState, exportModalVisible: Bool, reactorsVisible: Bool = false,
    selectionModalVisible: Bool = false, linkModalVisible: Bool = false
  ) -> Bool {
    state.isAnyModalShowing || exportModalVisible || reactorsVisible || selectionModalVisible
      || linkModalVisible
  }

  /// Whether the menu's call entries are drawn dimmed: a one-to-one chat's when its call cannot be
  /// placed now. A group's call is not the contact call, so its availability never dims the group's.
  static func callsDimmed(isGroup: Bool, availability: CallAvailability) -> Bool {
    !isGroup && !availability.buttonWorks
  }

  /// Which bars the chat shows over its list: the selection's, which takes the top and the bottom
  /// before a search does (a search is left by leaving the selection first, as on Android), or the
  /// search's, or its own.
  enum Bars { case selection, search, chat }

  static func bars(_ state: ChatUiState, selecting: Bool) -> Bars {
    selecting ? .selection : state.isSearching ? .search : .chat
  }

  /// What a double tap does, as Settings has it; the heart without a store.
  private var doubleTap: DoubleTapChoice { doubleTapStore?.choice ?? .default }

  /// The text of the bubbles and of the composer, at the size Settings has it.
  public var body: some View {
    content.environment(
      \.messageTextScale, CGFloat(messageTextSizeStore?.size.scale ?? MessageTextSize.default.scale)
    )
  }

  @ViewBuilder private var content: some View {
    let state = viewModel.state
    let reactorsVisible = state.isGroup && viewModel.reactions.reactorsOf != nil
    let selectionState = selection?.messages.state ?? MessageSelectionState()
    let blurred = Self.isBlurredBehind(
      state, exportModalVisible: viewModel.attachmentExport.state.isModalVisible,
      reactorsVisible: reactorsVisible,
      selectionModalVisible: selectionState.confirmingDelete || selectionState.forwarding
        || selectionState.selectingText
        || emojiPickerTarget != nil || pinSheetTarget != nil || unpinTarget != nil
        || reminderSheetTarget != nil,
      linkModalVisible: linkToConfirm != nil || showContactInfo || ipCall.pending != nil
        || ipGroupCall != nil)
    // Under the bubbles of the list, and held in the picker of a selected message
    let reactionStrips = viewModel.reactions.strips(ownDid: state.currentUserDid)

    let bars = Self.bars(state, selecting: selectionState.isSelecting)

    ZStack {
      // The chat's background, `Color(0xFF090C10)` in the Figma frame
      theme.colors.background.color.ignoresSafeArea()
      if state.conversation != nil {
        ChatWallpaper()
      }

      VStack(spacing: 0) {
        if let selection, bars == .selection {
          SelectionTopBar(count: selectionState.count, onExit: selection.messages.clear)
        } else if bars == .search {
          ChatSearchHeader(viewModel: viewModel)
        } else {
          header(state)
        }

        // Whistle status, or a group we left, sits directly under the header, above the
        // messages: it explains the disabled composer below, so it has to be read before the
        // composer is reached. A closed whistle and a group we left have no composer at all, and
        // this is the only thing saying why.
        ChatStatusBanner(
          content: ChatStatusBannerContent(state: state), banner: slots.statusBanner,
          onOpenTorSettings: { onEvent(.openTorSettings) })

        if state.needsSubscription, let name = state.otherParticipant {
          Button {
            onEvent(.openSubscription(.contact))
          } label: {
            Text(L10n.string(.chatNeedsSubscription, name))
              .font(.footnote)
              .foregroundStyle(.secondary)
              .multilineTextAlignment(.center)
              .frame(maxWidth: .infinity)
              .padding(.horizontal, .ui(16))
              .padding(.vertical, .ui(8))
          }
          .buttonStyle(.plain)
        }

        ZStack {
          if state.isReady {
            ChatMessageList(
              state: state,
              reactions: reactionStrips,
              onReactionClick: { id, emoji in
                if state.takesActions { viewModel.reactions.react(id, emoji) }
              },
              onDoubleTap: doubleTap.kind == .off ? nil : { onDoubleTap($0, state) },
              onShowReactors: { viewModel.reactions.showReactors($0, emoji: $1) },
              onRetryMessage: viewModel.onRetryMessage,
              onScrollTargetHandled: viewModel.clearScrollToMessage,
              onAttachmentAction: viewModel.onAttachmentAction,
              onVoiceSeek: viewModel.onVoiceSeek,
              onVoiceSpeedCycle: viewModel.onVoiceSpeedCycle,
              onOpenViewOnce: viewModel.onViewOnceOpen,
              onLoadOlder: viewModel.loadOlder,
              onAtLatest: viewModel.onAtLatest,
              onReply: viewModel.startReply,
              // Tapping a quote goes through the same jump a link into the chat takes: the window
              // grows to the original if it is older, then the list scrolls to it and highlights
              // it. Each tap is a new jump, also to an original the list has scrolled to already
              onQuoteClick: { viewModel.jumpToMessage($0, repeatable: true) },
              onLinkClick: { openLink($0, state) },
              onLinkCopy: copyLink,
              onScheduledClick: viewModel.onScheduledMessageClicked,
              selection: selection?.messages, calls: callEntries, groupCalls: groupCallRows,
              // The row of the call the strip offers, joined as from the strip
              liveCallID: state.isBlocked || !state.takesActions || !callsHere
                ? nil : joinable?.callId,
              onJoinCall: { callId in
                if callId != engagedCallId {
                  requestGroupCall(.join(callId: callId, from: .strip))
                }
              },
              pinnedIds: viewModel.pins.pinnedIds,
              onPinnedLineClick: { viewModel.jumpToMessage($0, repeatable: true) })
          } else if state.isLoadingMessages || state.isLoadingConversation {
            ChatLoadingContent()
          } else if state.error != nil {
            ErrorState(
              title: L10n.string(.errorStateChatTitle),
              message: L10n.string(.errorStateBodyDevice), onRetry: viewModel.retryLoading)
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The pinned banner is glass: the rows scroll under it, as they do under the composer.
        .safeAreaInset(edge: .top, spacing: 0) {
          VStack(spacing: 0) {
            if bars == .chat, let pin = viewModel.pins.banner {
              PinnedBanner(
                pin: pin, position: viewModel.pins.shown + 1, count: viewModel.pins.pins.count,
                senderName: pinSenderName(pin, state),
                onTap: {
                  if let id = viewModel.pins.bannerTapped() {
                    viewModel.jumpToMessage(id, repeatable: true)
                  }
                },
                onUnpin: PinRules.canUnpin(in: state.actingConversation)
                  ? { unpinTarget = pin.messageId } : nil)
            }
            // The call strip floats under the header, over the rows, as on Android
            if state.isGroup, let joinable, !state.isBlocked, state.takesActions, callsHere {
              let inIt = joinable.callId == engagedCallId
              // The call's own screen is over the app while this device is in it
              GroupCallToast(inIt: inIt) {
                if !inIt { requestGroupCall(.join(callId: joinable.callId, from: .strip)) }
              }
            }
          }
        }
        // The list scrolls behind the composer, whose height the inset keeps clear under the
        // newest message. There is none until the conversation row loads, so a closed whistle
        // never flashes one on the way in; a closed whistle and a group we left have none at all,
        // and the list takes the room back.
        .safeAreaInset(edge: .bottom, spacing: 0) {
          if let selection, bars == .selection {
            selectionBars(selection.messages, state, reactionStrips: reactionStrips)
          } else if bars == .search {
            // Where the composer is, so the arrows stay under the thumb and above the keyboard. A
            // closed whistle gets one too: every conversation can be searched
            ChatSearchNavigationBar(viewModel: viewModel)
              .padding(.horizontal, .ui(12))
              .padding(.vertical, .ui(15))
          } else if state.isBlocked {
            BlockedBar(
              name: state.headerTitle ?? L10n.string(.chatUnknownUser),
              onUnblock: { viewModel.onUnblockClicked() })
          } else if state.showsComposer {
            ChatComposer(
              viewModel: viewModel,
              isFocused: $isComposerFocused,
              actions: composerActions,
              // The microphone's reason shows only while the mic does
              microphoneRefusal: state.showsVoiceRecorder ? microphoneGate.refusal : nil)
          }
        }
      }
      // Android blurs the chat behind each of its sheets, which it hands its Haze state.
      .modalBlur(blurred)

      // The in-app camera covers the whole chat while a photo is taken or a video recorded
      // (docs/protocols/attachments.md, "On the device")
      if state.showCamera, let camera = slots.camera {
        camera()
      }

      // The photo editor covers the whole chat while a pending photo is edited (A13)
      if let session = viewModel.editing, let editor = slots.photoEditor {
        editor(
          session.image, viewModel.isSavingEdit, viewModel.onEditorDone, viewModel.onEditorClosed
        )
        .id(session.id)
      }

      modals(state)

    }
    // The editor's crop handles sit where the edge swipe goes back: while it is open the swipe
    // would leave the chat. The screen draws its own back button, so only the swipe goes.
    .navigationBarBackButtonHidden(viewModel.editing != nil)
    .sensoryFeedback(.impact, trigger: linkCopies)
    .sensoryFeedback(.impact, trigger: reactionPicks)
    .onAppear {
      viewModel.onAppear()
      viewModel.onScreenShown(true)
      // The other side deleted the chat while a screen covered this one
      if let twin = viewModel.takeTakenOverWhileCovered() {
        onEvent(.openTakenOverChat(conversationId: twin))
      } else if viewModel.takeGoneWhileCovered() {
        notifier?.show(.chatNoLongerAvailable)
        onEvent(.navigateBack)
      }
    }
    // There is no microphone background mode for voice notes, so a recording stops when the chat
    // leaves the screen or the app the foreground, and its note is kept
    // (docs/protocols/attachments.md, "On the device"). What arrives while the chat is not on
    // screen is not marked read, which would start a disappearing-messages timer unseen. A chat
    // under a pushed screen stays mounted and hears the app come back too, so it starts again only
    // while its own screen is in view.
    .onDisappear { viewModel.onScreenShown(false) }
    .onChange(of: scenePhase) { _, phase in
      if phase == .background { viewModel.onScreenStopped() }
      // Coming back, a grant made in Settings meanwhile clears the microphone's reason
      if phase == .active {
        microphoneGate.onScreenStarted()
        viewModel.onAppBecameActive()
      }
    }
    // A whistle can close while its field has focus: the organisation closes it mid-draft. The
    // field leaves with the composer, so the keyboard is sent away too instead of being left up
    // with nothing to type into. The in-app camera covers the composer, so the keyboard leaves with
    // it too, and so do the sheets, which the keyboard would cover from below.
    .onChange(
      of: !state.showsComposer || state.showCamera || viewModel.editing != nil
        || blurred,
      initial: true
    ) { _, hides in
      if hides { isComposerFocused = false }
    }
    .task {
      guard let calls else { return }
      for await next in calls.observeConversationLog(conversationID: viewModel.conversationId) {
        callEntries = next
      }
    }
    .task {
      let conversationId = viewModel.conversationId
      let mailbox = await calls?.isMailboxChat(conversationID: conversationId) ?? false
      isPrivate = mailbox
      guard mailbox, let calls else { return }
      // The chat on screen keeps its mailbox link open, and gives it back when it leaves
      await calls.setMailboxChatOpen(conversationID: conversationId, open: true)
      await withTaskCancellationHandler {
        try? await Task.sleep(for: .seconds(Int64.max / 1_000_000_000))
      } onCancel: {
        Task { await calls.setMailboxChatOpen(conversationID: conversationId, open: false) }
      }
    }
    .task {
      guard let observeTorForAll else { return }
      for await next in observeTorForAll() { torForAll = next }
    }
    .task(id: state.isGroup && scenePhase == .active) {
      // The strip peeks the room: only while the chat is on screen and the app is active
      guard state.isGroup, scenePhase == .active, let groupCalls else { return }
      // Nothing asks about the call once this ends, so the strip goes with it
      defer { joinable = nil }
      for await next in groupCalls.observeJoinable(groupId: viewModel.conversationId) {
        joinable = next
      }
    }
    .task(id: state.isGroup) {
      guard state.isGroup, let groupCalls else { return }
      for await next in groupCalls.observeCalls(groupId: viewModel.conversationId) {
        groupCallRows = next
      }
    }
    .task(id: state.isGroup) {
      guard state.isGroup, let groupCalls else { return }
      for await next in groupCalls.observeState() {
        engagedCallId = [.idle, .ended].contains(next.phase) ? nil : next.callId
      }
    }
    .task(id: state.isGroup) {
      guard state.isGroup, let calls else { return }
      for await next in calls.observeCallsHere(conversationID: viewModel.conversationId) {
        callsHere = next
      }
    }
    .task {
      guard let calls else { return }
      for await next in calls.observeCallable(conversationID: viewModel.conversationId) {
        callAvailability = next
      }
    }
    .alert(
      callBlockedText ?? "",
      isPresented: Binding(
        get: { callBlockedText != nil }, set: { if !$0 { callBlockedText = nil } })
    ) {}
    .task(id: scrollToMessageId) {
      if let scrollToMessageId { viewModel.jumpToMessage(scrollToMessageId) }
    }
    .task(id: viewerRequests?.pending) { await takeViewerRequest() }
    .task {
      for await event in viewModel.events {
        onEvent(event)
      }
    }
    .task(id: scenePhase == .active) {
      guard scenePhase == .active else { return }
      for await message in viewModel.transientMessages {
        notifier?.show(message)
      }
    }
    .onChange(of: selectionState.isSelecting ? state.messages.map(\.id) : []) { _, ids in
      selection?.messages.retain(Set(ids.map(CodeUnitKey.init)))
    }
    .task {
      guard let selection else { return }
      for await notice in selection.messages.notices { notifier?.show(notice) }
    }
    .task(id: scenePhase == .active) {
      guard scenePhase == .active else { return }
      for await message in viewModel.reactions.notices {
        notifier?.show(message)
      }
    }
    .task(id: scenePhase == .active) {
      guard scenePhase == .active else { return }
      for await message in viewModel.pins.notices {
        notifier?.show(message)
      }
    }
    .task(id: scenePhase == .active) {
      guard scenePhase == .active else { return }
      for await message in viewModel.reminders.notices {
        notifier?.show(message)
      }
    }
    // The attach sheet's pickers (docs/protocols/attachments.md, "On the device"): the photo
    // picker, at most a descriptor's worth of items, photos and videos where a peer receives videos
    // and photos only elsewhere, which needs no photo library permission; and the document picker.
    // Both hand their picks to the view model, which reads what each pick is before any row exists,
    // and marks the composer busy from the moment the picker closes with picks still being staged.
    .sheet(item: $pickerRequest) { request in
      if let attachmentPicking {
        let viewModel = viewModel
        AttachmentPickerSheet(
          request: request, picking: attachmentPicking,
          onFinished: { staging in
            pickerRequest = nil
            if staging { viewModel.onPicksStaging() }
          },
          onPicked: { uris in
            switch request {
            case .photos: viewModel.onPhotosPicked(uris)
            case .documents: viewModel.onDocumentsPicked(uris)
            }
          }
        )
        .ignoresSafeArea()
      }
    }
  }

  private func header(_ state: ChatUiState) -> some View {
    let title =
      state.isNoteToSelf
      ? L10n.string(.noteToSelfTitle) : state.headerTitle ?? L10n.string(.chatUnknownUser)
    return ChatHeader(
      title: title,
      seed: viewModel.conversationId,
      // Groups show their size. One-to-one chats show nothing: there is no presence signal yet,
      // and a placeholder would claim everyone was online. A group we are no longer in shows
      // nothing either: its member list is frozen, and the banner says why.
      subtitle: state.isBlocked
        ? L10n.string(.chatBlockedSubtitle)
        : state.isGroup && !state.isGroupLeft
          ? L10n.plural(.groupMemberCount, count: state.memberCount) : nil,
      isWhistle: state.isWhistle,
      isNoteToSelf: state.isNoteToSelf,
      logoUrl: state.headerLogoUrl,
      picture: state.headerPicture,
      isGroup: state.isGroup,
      isMuted: state.isMuted,
      isPrivate: isPrivate,
      onBackClick: viewModel.navigateBack,
      onHeaderClick: viewModel.onHeaderClicked,
      onMoreClick: viewModel.onMoreOptions)
  }

  private func groupCallHeader(_ state: ChatUiState) -> GroupCallHeader {
    guard state.isGroup, state.takesActions, callsHere else { return .hidden }
    return GroupCallHeader.of(
      offered: groupCalls != nil && state.conversation?.status == .active,
      blocked: state.isBlocked, joinable: joinable)
  }

  @ViewBuilder
  private func modals(_ state: ChatUiState) -> some View {
    attachmentModals(state)
    groupModals(state)
    menuModals(state)
    reactorsModal(state)
    selectionModals(state)
    pinModals
    reminderModal
    linkModal
  }

  /// In a group, the sheet that names who reacted.
  @ViewBuilder
  private func reactorsModal(_ state: ChatUiState) -> some View {
    if let id = viewModel.reactions.reactorsOf, state.isGroup {
      let you = L10n.string(.chatReplyToYou)
      let unknown = L10n.string(.chatUnknownUser)
      ReactorsSheet(
        lines: reactorsOf(viewModel.reactions.reactions, messageId: id).map { reaction in
          let isOwn = state.currentUserDid.map { KotlinText.equals(reaction.reactorDid, $0) }
          return ReactorLine(
            name: isOwn == true ? you : state.senderNameFor(reaction.reactorDid) ?? unknown,
            // Our own is taken back by a tap, where the chat takes it
            emoji: reaction.emoji, own: isOwn == true && state.takesActions)
        },
        initialEmoji: viewModel.reactions.reactorsEmoji,
        onRemoveOwn: { viewModel.reactions.react(id, $0) },
        onDismiss: viewModel.reactions.dismissReactors)
    }
  }

  /// The bottom of the chat in selection mode: one panel: the reaction picker, while exactly one
  /// message that takes a reaction is selected, over the action bar.
  @ViewBuilder
  private func selectionBars(
    _ model: MessageSelectionViewModel, _ state: ChatUiState,
    reactionStrips: [String: ReactionStripUi]
  ) -> some View {
    let chosen = selected(model.state, state)
    let picker = MessageSelectionRules.reactionTarget(chosen, in: state.actingConversation).map {
      target in
      ReactionPicker(
        bar: viewModel.reactions.quickBar,
        held: reactionStrips[target.id]?.ownEmoji,
        onPick: { emoji in
          reactionPicks += 1
          viewModel.reactions.react(target.id, emoji)
          model.clear()
        },
        onMore: { emojiPickerTarget = target.id })
    }
    let target = exportTarget(model.state, state)
    let export = viewModel.attachmentExport
    MessageActionBar(
      picker: picker,
      actions: MessageSelectionRules.actionsOf(
        chosen, in: state.conversation, canReply: state.canReply, isOwn: isOwn(state),
        pinnedIds: viewModel.pins.pinnedIds, takesActions: state.takesActions,
        exports: model.state.exports(of: target)),
      onAction: { act($0, selection: model, state) }
    )
    .task(id: target?.id) {
      await model.offerExports(of: target) { await export.offered($0) }
    }
  }

  private func exportTarget(_ selectionState: MessageSelectionState, _ state: ChatUiState)
    -> AttachmentUi?
  {
    MessageSelectionRules.exportTarget(
      selected(selectionState, state), pressed: selectionState.pressedAttachmentId,
      canExport: state.canExportAttachments, isWhistle: state.isWhistle, isOwn: isOwn(state))
  }

  /// A double tap on a bubble: what the setting says, through the same check and path as the
  /// message menu, the swipe and Edit. Nothing, not even the haptic, when it does not apply.
  private func onDoubleTap(_ id: String, _ state: ChatUiState) {
    guard
      let message = state.sortedMessages.first(where: { KotlinText.equals($0.id, id) }),
      let outcome = DoubleTapRules.resolve(
        doubleTap, message: message, in: state.actingConversation, canReply: state.canReply,
        isOwn: isOwn(state)(message))
    else { return }
    reactionPicks += 1
    switch outcome {
    case .react(let emoji): viewModel.reactions.react(id, emoji)
    case .reply: viewModel.startReply(id)
    case .edit: viewModel.startEdit(id)
    }
  }

  /// Does what the attachment viewer, now closed, left for this chat: show the message it was
  /// opened on, or reply to it.
  private func takeViewerRequest() async {
    guard let viewerRequests, let request = viewerRequests.pending,
      request.conversationId == viewModel.conversationId
    else { return }
    await viewerRequests.serve(
      request,
      jumpTo: { viewModel.jumpToMessage($0) },
      messageHeld: {
        viewModel.state.messages.contains { KotlinText.equals($0.id, request.messageId) }
      },
      canReply: { viewModel.state.canReply },
      startReply: { viewModel.startReply($0) })
  }

  private func isOwn(_ state: ChatUiState) -> (Message) -> Bool {
    { isOwnMessage(senderId: $0.senderId, currentUserDid: state.currentUserDid) }
  }

  /// The delete sheet and the forward picker of the selection.
  @ViewBuilder
  private func selectionModals(_ state: ChatUiState) -> some View {
    if let selection {
      let model = selection.messages
      let selectionState = model.state
      if let target = emojiPickerTarget, state.takesActions {
        EmojiPickerSheet(
          recent: viewModel.reactions.recentEmoji,
          held: viewModel.reactions.strips(ownDid: state.currentUserDid)[target]?.ownEmoji,
          onPick: { emoji in
            reactionPicks += 1
            viewModel.reactions.react(target, emoji)
            emojiPickerTarget = nil
            model.clear()
          },
          onDismiss: { emojiPickerTarget = nil })
      }
      if selectionState.selectingText,
        let text = MessageSelectionRules.copyText(
          selected(selectionState, state))
      {
        SelectTextSheet(text: text, onDismiss: model.clear)
      }
      if selectionState.confirmingDelete {
        let chosen = selected(selectionState, state)
        DeleteMessagesSheet(
          count: selectionState.count,
          canDeleteForEveryone: MessageSelectionRules.canDeleteForEveryone(
            chosen, in: state.actingConversation, isOwn: isOwn(state)),
          isWhistle: state.isWhistle,
          onDeleteForMe: model.deleteForMe, onDeleteForEveryone: model.deleteForEveryone,
          onDismiss: model.dismissDelete)
      }
      if selectionState.forwarding, let conversationId = state.conversation?.id {
        ForwardPickerSheet(
          viewModel: selection.forwardPicker, sourceConversationId: conversationId,
          messageIds: selectionState.selectedIds, onDismiss: model.closeForward,
          onForwarded: { _ in
            model.clear()
            notifier?.show(.forwardStarted)
          })
      }
    }
  }

  /// The messages of `state` the selection holds, in the order of the list.
  private func selected(_ selectionState: MessageSelectionState, _ state: ChatUiState) -> [Message]
  {
    state.sortedMessages.filter { message in
      selectionState.selectedIds.contains { KotlinText.equals($0, message.id) }
    }
  }

  private func act(
    _ action: MessageAction, selection model: MessageSelectionViewModel, _ state: ChatUiState
  ) {
    switch action {
    case .copy:
      let chosen = selected(model.state, state)
      guard let text = MessageSelectionRules.copyText(chosen) else { return }
      SensitivePasteboard.copy(text)
      model.clear()
      notifier?.show(.messageCopied)
    case .selectText: model.openSelectText()
    case .edit:
      if let target = MessageSelectionRules.editTarget(
        selected(model.state, state), in: state.conversation, canReply: state.canReply,
        isOwn: isOwn(state))
      {
        viewModel.startEdit(target.id)
      }
      model.clear()
    case .forward: model.openForward()
    case .save:
      model.export(
        .save, of: exportTarget(model.state, state), through: viewModel.attachmentExport)
    case .share:
      model.export(
        .share, of: exportTarget(model.state, state), through: viewModel.attachmentExport)
    case .pin: pinSheetTarget = selected(model.state, state).first?.id
    case .unpin:
      if let target = selected(model.state, state).first {
        viewModel.pins.set(target.id, for: nil)
      }
      model.clear()
    case .remind, .editReminder: reminderSheetTarget = selected(model.state, state).first?.id
    case .removeReminder:
      if let target = selected(model.state, state).first {
        viewModel.reminders.set(target.id, nil)
      }
      model.clear()
    case .delete: model.askDelete()
    }
  }

  /// The sheet that sets or changes the reminder of a note.
  @ViewBuilder
  private var reminderModal: some View {
    if let target = reminderSheetTarget {
      NoteReminderSheet(
        current: viewModel.state.messages.first { KotlinText.equals($0.id, target) }?.reminder,
        onSet: { reminder in
          viewModel.reminders.set(target, reminder)
          reminderSheetTarget = nil
          selection?.messages.clear()
        },
        onDismiss: { reminderSheetTarget = nil })
    }
  }

  /// The sheet that asks how long to pin a message, and the one that offers to unpin.
  @ViewBuilder
  private var pinModals: some View {
    if let target = pinSheetTarget {
      PinDurationSheet(
        onPin: { duration in
          viewModel.pins.set(target, for: duration)
          pinSheetTarget = nil
          selection?.messages.clear()
        },
        onDismiss: { pinSheetTarget = nil })
    }
    if let target = unpinTarget {
      UnpinSheet(
        onUnpin: {
          viewModel.pins.set(target, for: nil)
          unpinTarget = nil
        },
        onDismiss: { unpinTarget = nil })
    }
  }

  /// Who the banner says sent the pinned message.
  private func pinSenderName(_ pin: MessagePin, _ state: ChatUiState) -> String {
    if isOwnMessage(senderId: pin.senderId, currentUserDid: state.currentUserDid) {
      return L10n.string(.chatReplyToYou)
    }
    return state.senderNameFor(pin.senderId) ?? L10n.string(.chatUnknownUser)
  }

  /// A link of a whistle thread waits for a yes, with its whole address on screen.
  @ViewBuilder
  private var linkModal: some View {
    if let url = linkToConfirm {
      LinkConfirmModal(
        url: url,
        onConfirm: {
          linkToConfirm = nil
          openExternally(url)
        },
        onDismiss: { linkToConfirm = nil })
    }
  }

  @ViewBuilder
  private func attachmentModals(_ state: ChatUiState) -> some View {
    let viewModel = viewModel
    // The attach sheet, from the composer's "+" control. The pickers are opened here; the camera
    // is the view model's, since it covers the chat. A whistle thread offers only what its
    // organisation receives: the camera and the photos for images, the files for files, and never
    // a video (docs/protocols/attachments.md).
    if state.showAttachSheet {
      attachSheet(state)
    }

    // A warning Send waits on in a whistle thread (docs/protocols/attachments.md): the photo
    // warning, or a document's sheet with its name choice. It lives in the view model, so it
    // survives the screen's own state; the count of warnings left tells each one of a row apart, so
    // each arms its confirm afresh.
    if let confirmation = state.whistleConfirmation {
      WhistleAttachmentWarningModal(
        warning: confirmation.warning,
        onConfirm: viewModel.onWhistleWarningConfirmed,
        onDismiss: viewModel.onWhistleWarningDismissed,
        documentName: confirmation.displayName,
        keepOriginalName: confirmation.keepOriginalName,
        onKeepOriginalNameChange: viewModel.onKeepOriginalNameChanged,
        stepKey: state.whistleConfirmations.count
      )
      .id(state.whistleConfirmations.count)
    }

    // A received item's export menu, with its confirmation (docs/protocols/attachments.md, "On the
    // device")
    AttachmentExportHost(export: viewModel.attachmentExport)
  }

  private func attachSheet(_ state: ChatUiState) -> AttachSheet {
    let viewModel = viewModel
    let onCameraClick: (() -> Void)? =
      state.offersPhotos ? { viewModel.onCameraRequested() } : nil
    let photos = AttachmentPickerRequest.photos(offersVideo: state.offersVideo)
    let onPhotosClick: (() -> Void)? =
      state.offersPhotos
      ? {
        viewModel.onAttachSheetDismissed()
        openPicker(photos)
      } : nil
    let onFilesClick: (() -> Void)? =
      state.offersFiles
      ? {
        viewModel.onAttachSheetDismissed()
        openPicker(.documents)
      } : nil
    return AttachSheet(
      onDismiss: { viewModel.onAttachSheetDismissed() }, onCameraClick: onCameraClick,
      onPhotosClick: onPhotosClick, onFilesClick: onFilesClick)
  }

  /// Opens the picker `request` names, once the sheet has gone; nothing without a picker.
  private func openPicker(_ request: AttachmentPickerRequest) {
    guard attachmentPicking != nil else { return }
    pickerRequest = request
  }

  /// What the composer's attachment controls call: the view model's handlers, and the mic's
  /// grant in front of its press.
  private var composerActions: ChatComposerActions {
    ChatComposerActions(
      viewModel: viewModel, microphoneGate: microphoneGate,
      onSettingsUnavailable: { notifier?.show(.errorUnableToOpenSettings) })
  }

  /// A tap on a link or a preview card. A tap opens the page in whatever app takes it; in a
  /// whistle thread or over Tor it first asks, with the whole address, because there a link can
  /// come from anyone who got hold of the thread, and over Tor the page opens outside Tor.
  private func openLink(_ url: String, _ state: ChatUiState) {
    let confirms = LinkTapAction.confirmsLinks(
      isWhistle: state.isWhistle, isConversationLoaded: state.conversation != nil,
      torForAll: torForAll)
    switch LinkTapAction.of(url, confirmsLinks: confirms) {
    case .open(let url): openExternally(url)
    case .confirm(let url): linkToConfirm = url
    }
  }

  private func openExternally(_ url: String) {
    LinkOpener.open(url, using: openURL) { notifier?.show($0) }
  }

  /// A long press on a link: the address goes to the pasteboard, on this phone only and for a
  /// minute (`SensitivePasteboard`), with a haptic and a note.
  private func copyLink(_ url: String) {
    SensitivePasteboard.copy(url)
    linkCopies += 1
    notifier?.show(.chatLinkCopied)
  }

  @ViewBuilder
  private func groupModals(_ state: ChatUiState) -> some View {
    let viewModel = viewModel
    // Member list, opened from the group header
    if state.showMembersSheet {
      // Nobody can be invited into a group we left
      let onAddMembers: (() -> Void)? =
        state.isGroupLeft || !state.takesActions ? nil : { viewModel.onAddMembersClicked() }
      GroupMembersSheet(
        groupId: viewModel.conversationId,
        members: state.members,
        onDismiss: { viewModel.onMembersSheetDismissed() },
        onAddMembersClick: onAddMembers,
        // Only a member the creator can remove carries the action (`docs/protocols/groups.md`,
        // "Leaving and removal")
        onRemoveMemberClick: { viewModel.onRemoveMemberClicked($0) },
        groupName: state.conversation?.name ?? "",
        // Only the creator renames the group
        onRenameGroup: state.canRenameGroup ? { viewModel.onRenameGroup($0) } : nil,
        groupPicture: state.headerPicture,
        onGroupPicture: state.canRenameGroup ? { viewModel.onGroupPictureChosen($0) } : nil,
        onRemoveGroupPicture: state.canRenameGroup ? { viewModel.onGroupPictureRemoved() } : nil,
        hasNoAdmin: state.groupAdmin.isGone,
        onNewGroupWithSameMembers: state.groupAdmin.isGone && state.takesActions
          ? {
            if let name = viewModel.onNewGroupWithSameMembers() {
              onNewGroup(name, viewModel.conversationId)
            }
          } : nil)
    }

    if let member = state.memberPendingRemoval {
      RemoveGroupMemberConfirmationModal(
        memberName: member.name, missesSomeone: state.removalMissesSomeone,
        onConfirm: { viewModel.onRemoveMemberConfirmed() },
        onDismiss: { viewModel.onRemoveMemberDismissed() })
    }

    if state.showLeaveGroupConfirmation {
      LeaveGroupConfirmationModal(
        asAdmin: state.leaveAsAdmin,
        onSuccessorChosen: { viewModel.onSuccessorChosen($0) },
        onConfirm: { viewModel.onLeaveGroupConfirmed() },
        onDismiss: { viewModel.onLeaveGroupDismissed() })
    }
  }

  /// A call entry of the chat menu: nil where calls are not offered, and where they are not
  /// possible right now it still shows, and the tap says why.
  private func callEntry(_ media: CallMedia, _ state: ChatUiState) -> (() -> Void)? {
    if state.isBlocked { return nil }
    if state.isGroup {
      // Either entry joins the call that is on, and starts one only while none is
      let header = groupCallHeader(state)
      if header == .hidden { return nil }
      return {
        viewModel.onChatMenuDismissed()
        if case .join(let callId) = header {
          requestGroupCall(
            .join(callId: callId, from: .callButton(video: media == .video)))
        } else {
          requestGroupCall(.start(video: media == .video))
        }
      }
    }
    switch callAvailability {
    case .notOffered, .notCallable: return nil
    case .available:
      return {
        viewModel.onChatMenuDismissed()
        let id = viewModel.conversationId
        afterSubscriptionCheck { Task { await calls?.start(conversationID: id, media: [media]) } }
      }
    case .ipWarning:
      return {
        viewModel.onChatMenuDismissed()
        afterSubscriptionCheck {
          ipCall.ask(conversationID: viewModel.conversationId, media: [media])
        }
      }
    case .busy: return { blockCall(L10n.string(.callBusy)) }
    }
  }

  /// Starts a group call after the subscription check, or joins one: a free account can join a
  /// room but not open one. A start that finds the group's call on, before the strip showed it,
  /// joins that call with no subscription check. A refusal says why in an alert; the IP warning of
  /// Medium and Maximum comes first and asks again once accepted, for the call it resolved to. A
  /// linked device joins as any other, and is refused only a start, before the subscription check.
  private func requestGroupCall(_ request: GroupCallRequest, warned: Bool = false) {
    guard let groupCalls else { return }
    let ask: @MainActor (GroupCallRequest) -> Void = { request in
      Task { @MainActor in
        let entry =
          switch request {
          case .start(let video):
            await groupCalls.start(
              groupId: viewModel.conversationId, video: video, warned: warned)
          case .join(let callId, let origin):
            await groupCalls.join(callId: callId, warned: warned, from: origin)
          }
        switch entry {
        case .started, .microphoneRefused, .replaced: break
        case .needsIpWarning: ipGroupCall = request
        case .failed(.needsSubscription): onEvent(.openSubscription(.call))
        case .failed(let failure): callBlockedText = GroupCallText.failure(failure)
        }
      }
    }
    guard case .start(let video) = request else { return ask(request) }
    Task { @MainActor in
      if let open = await groupCalls.openCall(groupId: viewModel.conversationId) {
        ask(.join(callId: open, from: .callButton(video: video)))
      } else {
        afterSubscriptionCheck { ask(request) }
      }
    }
  }

  /// Runs `proceed` unless the person has to subscribe first, which opens the paywall.
  private func afterSubscriptionCheck(_ proceed: @escaping @MainActor () -> Void) {
    guard let needsSubscription else { return proceed() }
    Task { @MainActor in
      if await needsSubscription() { onEvent(.openSubscription(.call)) } else { proceed() }
    }
  }

  private func blockCall(_ text: String) {
    viewModel.onChatMenuDismissed()
    callBlockedText = text
  }

  /// What it costs to use a chat of a linked device here, with yes and no. Where it cannot be
  /// `offered`, why the chat takes no message, with one button to close it.
  private func chatSetupModal(_ setup: ChatSetup, offered: Bool) -> InfoModal {
    let viewModel = viewModel
    let close: () -> Void = { viewModel.onChatSetupClosed() }
    return InfoModal(
      isVisible: true,
      title: L10n.string(offered ? .linkedChatUseHere : .linkedChatNotSetUpTitle),
      message: chatSetupMessage(setup, offered: offered),
      primaryButtonText: L10n.string(offered ? .linkedChatYes : .buttonClose),
      secondaryButtonText: offered ? L10n.string(.linkedChatNo) : nil,
      onPrimaryClick: offered ? { viewModel.onChatSetupAccepted() } : close,
      onSecondaryClick: close,
      onDismiss: close)
  }

  @ViewBuilder
  private func menuModals(_ state: ChatUiState) -> some View {
    let viewModel = viewModel
    // Overflow menu from the header: the same sheet a long press on the chat list raises
    if state.showChatMenu, let conversation = state.conversation {
      // Nil for anything that is not a live whistle, which keeps the entry off one-to-one chats,
      // groups, and whistles that are already closed
      let onCloseWhistle: (() -> Void)? =
        state.canCloseWhistle ? { viewModel.onCloseWhistleClicked() } : nil
      ChatMenuModal(
        chat: ChatItemModel(conversation: conversation),
        onDismiss: { viewModel.onChatMenuDismissed() },
        onAction: { viewModel.onChatMenuActionClicked(chatMenuAction($0)) },
        onVoiceCall: callEntry(.audio, state),
        onVideoCall: callEntry(.video, state),
        callsDimmed: Self.callsDimmed(isGroup: state.isGroup, availability: callAvailability),
        onCloseWhistle: onCloseWhistle,
        onLeaveGroup: chatMenuLeaveGroup(state) { viewModel.onLeaveGroupClicked() },
        // Every conversation can be searched, a closed one included
        onSearch: { viewModel.onChatMenuActionClicked(.search) },
        // Every conversation has a media screen, a whistle thread and a closed chat included
        onMedia: { viewModel.onMediaClicked() },
        // Nil where the chat cannot have a timer: a whistle, a closed chat
        onTimer: state.canSetTimer ? { viewModel.onTimerSheetRequested() } : nil,
        // Nil in a group, a whistle, the note to self and a chat that is not live
        onContactInfo: conversation.hasContactInfo && slots.contactInfo != nil
          ? {
            viewModel.onChatMenuDismissed()
            showContactInfo = true
          } : nil,
        onBlock: state.canBlock && !state.isBlocked ? { viewModel.onBlockClicked() } : nil,
        onUnblock: state.isBlocked ? { viewModel.onUnblockClicked() } : nil,
        // Nil in a whistle thread and in the note to self
        onReport: state.canReport ? { viewModel.onReportClicked() } : nil,
        onUseHere: state.canAskForChat ? { viewModel.onChatSetupRequested() } : nil)
    }

    if state.isChatSetupShowing, let setup = state.chatSetup {
      chatSetupModal(setup, offered: state.chatSetupOffered)
    }

    if state.showBlockConfirmation {
      GroupConfirmationModal(
        texts: .blockContact(state.headerTitle ?? L10n.string(.chatUnknownUser)),
        onConfirm: {
          let id = viewModel.conversationId
          Task {
            await calls?.endCall(withConversation: id)
            viewModel.onBlockConfirmed()
          }
        },
        onDismiss: { viewModel.onBlockDismissed() })
    }

    if state.showReportSheet {
      ReportSheet(
        name: state.headerTitle ?? L10n.string(.chatUnknownUser),
        canBlock: state.canBlock && !state.isBlocked,
        onBlock: {
          let id = viewModel.conversationId
          Task {
            await calls?.endCall(withConversation: id)
            viewModel.onReportBlock()
          }
        },
        onDismiss: { viewModel.onReportDismissed() })
    }

    if ipCall.pending != nil {
      GroupConfirmationModal(
        texts: .callIp,
        onConfirm: {
          guard let calls else { return }
          Task { await ipCall.confirm(calls: calls) }
        },
        onDismiss: { ipCall.cancel() })
    }

    if let request = ipGroupCall {
      GroupConfirmationModal(
        texts: request.isJoin ? .callIpAnswer : .callIp,
        onConfirm: {
          ipGroupCall = nil
          requestGroupCall(request, warned: true)
        },
        onDismiss: { ipGroupCall = nil })
    }

    if showContactInfo, let contactInfo = slots.contactInfo {
      contactInfo { showContactInfo = false }
    }

    if state.showCloseWhistleConfirmation,
      let closeWhistleConfirmation = slots.closeWhistleConfirmation
    {
      closeWhistleConfirmation()
    }

    ScheduledSendHost(state: state, viewModel: viewModel)

    if state.showsVoiceWarningDialog {
      WhistleVoiceWarningModal(
        onWriteInstead: {
          viewModel.onVoiceWarningDismissed()
          isComposerFocused = true
        },
        onRecordAnyway: { viewModel.onVoiceWarningDismissed() })
    }

    if state.showTimerSheet {
      ChatTimerSheet(
        currentSecs: state.timerSecs,
        onChoose: { viewModel.onTimerOptionChosen($0) },
        onDismiss: { viewModel.onTimerSheetDismissed() })
    }

    if state.showMuteSheet {
      MuteDurationSheet(
        onChoose: { viewModel.onMuteDurationChosen($0) },
        onDismiss: { viewModel.onMuteSheetDismissed() })
    }

    DeleteConfirmationModal(
      isVisible: state.showDeleteConfirmation,
      // A group not set up here is not left: its delete is of the copy on this device
      itemType: DeleteConfirmationType(
        conversationType: state.conversation?.type, status: state.actingConversation?.status),
      // Deleted here only, where the other side cannot be told yet
      alsoDelete: state.actingConversation.flatMap {
        DeleteReach.isOffered(for: $0)
          ? AlsoDeleteChoice.of(count: 1, type: $0.type, name: $0.displayName) : nil
      },
      // A group not set up here is not left, so nobody takes it over
      successors: state.chatSetup == nil ? state.leaveAsAdmin?.choice : nil,
      onSuccessorChosen: { viewModel.onSuccessorChosen($0) },
      onDeleteConfirmed: { viewModel.onDeleteConfirmed(alsoOnOtherSide: $0) },
      onDismiss: { viewModel.onDeleteConfirmationDismissed() })
    if state.showDeleteProgress { DeleteProgressOverlay() }
    if state.showDeleteUnreachable {
      UnreachableDeleteModal(
        name: state.conversation?.displayName ?? "",
        onTryAgain: { viewModel.onDeleteConfirmed(alsoOnOtherSide: true) },
        onThisPhoneOnly: { viewModel.onDeleteConfirmed(alsoOnOtherSide: false) },
        onDismiss: { viewModel.onDeleteUnreachableDismissed() })
    }
  }
}

/// What the dialog of a chat that is not set up says.
func chatSetupMessage(_ setup: ChatSetup, offered: Bool) -> String {
  guard offered else {
    return L10n.string(ChatStatusBannerContent(setup: setup, offered: false).messageKey)
  }
  let cost = L10n.string(.linkedChatUseHereCost)
  // A new chat gets there without being asked for
  return setup == .beingSetUp ? "\(cost)\n\n\(L10n.string(.linkedChatUseHereByItself))" : cost
}

/// The Leave group entry the screen gives `ChatMenuModal` for `state`: `leave` for an ACTIVE group,
/// nil for anything else, which keeps the entry off one-to-one chats, whistles, a group we already
/// left and one we are leaving.
func chatMenuLeaveGroup(
  _ state: ChatUiState, leave: @escaping () -> Void
) -> (() -> Void)? {
  state.canLeaveGroup ? leave : nil
}

/// The domain's menu action for an action of `ChatMenuModal`.
func chatMenuAction(_ action: ChatMenuModalAction) -> ChatMenuAction {
  switch action {
  case .chat: .chat
  case .mute: .mute
  case .unmute: .unmute
  case .delete: .delete
  }
}

/// The loading state: a spinner in the middle.
private struct ChatLoadingContent: View {
  @Environment(\.nyxTheme) private var theme
  var body: some View {
    ProgressView()
      .tint(theme.colors.content.color)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
