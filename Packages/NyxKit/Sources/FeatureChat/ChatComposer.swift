import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// What the composer's attachment controls call: the view model's handlers, as Android's
/// `MessageInputSection` takes them one by one.
struct ChatComposerActions {
  /// The X of the reply bar.
  let onCancelReply: () -> Void
  /// The X of the edit bar.
  let onCancelEdit: () -> Void
  /// The X of the link preview.
  let onDismissLinkPreview: () -> Void
  let onAttachClick: () -> Void
  /// A GIF or WebP pasted into the field, with the extension its type names.
  var onPasteAnimatedImage: @MainActor (Data, String) -> Void = { _, _ in }
  let onRemoveAttachment: (PendingAttachment) -> Void
  let onSendAsFileChange: (PendingAttachment, Bool) -> Void
  /// The edit button of a photo's chip; nil where no editor is wired.
  var onEditAttachment: ((PendingAttachment) -> Void)?
  /// The "View once" switch under the strip was flipped.
  let onViewOnceChange: (Bool) -> Void
  let onRemoveVoiceNote: () -> Void
  /// The pending voice note's play or pause, its track's seek (a fraction of its length) and the
  /// speed chip.
  let onVoiceDraftPlay: () -> Void
  let onVoiceDraftSeek: (Float) -> Void
  let onVoiceSpeedCycle: () -> Void
  /// The mic was pressed: the caller checks the microphone grant and starts.
  let onVoicePress: () -> Void
  let onVoiceRelease: () -> Void
  let onVoiceCancel: () -> Void
  /// The held mic was slid up: the recording goes on without the finger.
  let onVoiceLock: () -> Void
  /// The locked bar's send: the note is stopped and sent.
  let onVoiceSend: () -> Void
  /// The microphone's reason was acted on: ask again, or open Settings.
  let onAllowMicrophone: () -> Void
  /// An image was pasted into the field or inserted by a keyboard.
  let onImagePaste: (PastedImage) -> Void
  /// A member of the mention list was tapped.
  let onPickMention: (GroupMember) -> Void
}

extension ChatComposerActions {
  /// The composer's actions for `viewModel`'s conversation: each is the view model's own, and the
  /// mic goes through `microphoneGate`, which starts the recording once the microphone is granted.
  /// `onSettingsUnavailable` is told when Allow could not open Settings.
  @MainActor
  init(
    viewModel: ChatViewModel, microphoneGate: MicrophoneGate,
    onSettingsUnavailable: @escaping () -> Void
  ) {
    self.init(
      onCancelReply: viewModel.cancelReply,
      onCancelEdit: viewModel.cancelEdit,
      onDismissLinkPreview: viewModel.dismissLinkPreview,
      onAttachClick: viewModel.onAttachClicked,
      onPasteAnimatedImage: viewModel.onAnimatedImagePasted,
      onRemoveAttachment: viewModel.onRemoveAttachment,
      onSendAsFileChange: viewModel.onSendAsFileChanged,
      onEditAttachment: viewModel.photoEditor.map { _ in { viewModel.onEditAttachment($0) } },
      onViewOnceChange: viewModel.onViewOnceChanged,
      onRemoveVoiceNote: viewModel.onRemoveVoiceNote,
      onVoiceDraftPlay: viewModel.onVoiceDraftPlay,
      onVoiceDraftSeek: viewModel.onVoiceDraftSeek,
      onVoiceSpeedCycle: viewModel.onVoiceSpeedCycle,
      onVoicePress: {
        if viewModel.holdsVoicePressForWarning() { return }
        microphoneGate.onVoicePress(startRecording: viewModel.onVoiceRecordPressed)
      },
      onVoiceRelease: viewModel.onVoiceRecordReleased,
      onVoiceCancel: viewModel.onVoiceRecordCancelled,
      onVoiceLock: viewModel.onVoiceRecordLocked,
      onVoiceSend: viewModel.onVoiceRecordSent,
      onAllowMicrophone: {
        if !microphoneGate.onAllowMicrophone() { onSettingsUnavailable() }
      },
      onImagePaste: viewModel.onImagePasted,
      onPickMention: viewModel.pickMention)
  }
}

/// The composer at the bottom of the chat.
///
/// It is drawn only while `ChatUiState.showsComposer`. While a whistle waits to be accepted it
/// stops taking input and Send never appears; the banner above the list is what says why. A
/// whistle's field asks the keyboard not to autocorrect it, which keeps what a source types out of
/// the keyboard's suggestions; direct and group chats keep the keyboard's default behaviour.
///
/// Above the field, on the same glass, the selection strip holds what is about to be sent, with
/// "Send as file" for the picked photo whose chip is tapped (docs/protocols/attachments.md, "On the
/// device"). While a voice note records, the strip stands in the field's place (the time, the
/// waveform and the cancel cue while the mic is held, the bin before them once it is locked); the
/// field stays under it, so the keyboard stays up. Send and the mic share one slot: Send once the
/// draft has something to send and fits the limit, the hold-to-record mic while it has nothing.
/// Under the field, one line at a time: the attach control's reason once it has been tapped, else
/// the mic's: why the microphone is needed, with a way to ask again (`microphoneRefusal`). A tap
/// on the mic draws "Hold to record" over the field instead.
struct ChatComposer: View {
  @Environment(\.nyxTheme) private var theme
  @Environment(\.messageTextScale) private var textScale
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  /// Compose's long-press timeout: the wait before a press counts as a hold.
  static let holdConfirmDelay: Duration = .milliseconds(400)
  /// Inter Light at the size of the bubble's text (`NyxTypography.chatTextSize`), so a message is
  /// drawn at the size it was typed at.
  static let fieldStyle = NyxTextStyle.compose(
    fontFamily: .inter, fontWeight: .light, fontSize: NyxTypography.chatTextSize)

  let state: ChatUiState
  let isFocused: FocusState<Bool>.Binding
  let actions: ChatComposerActions
  /// The time and loudness of the recording, which only the strip reads.
  let voiceMeter: VoiceMeter
  let microphoneRefusal: MicrophoneRefusal?
  let onMessageChange: @MainActor (String) -> Void
  let onSend: () -> Void
  /// The long press on Send: the time to send the draft at.
  let onScheduleSend: () -> Void
  /// Where the Send and mic slot stands, in the window: a layout test's probe, nil in the app,
  /// which then reads no geometry.
  var onSendSlotFrame: ((CGRect) -> Void)?

  /// How far the held mic has been slid towards cancelling, for the pill's cue.
  @State private var voiceSlide: Float = 0
  /// How far it has been slid up towards locking, for the lock pill above the mic.
  @State private var voiceLockSlide: Float = 0
  /// The mic has been slid to the lock and the pill is closing, before the composer turns locked.
  @State private var voiceLocking = false
  /// The press has lasted as long as a long press (`holdConfirmDelay`): the recorder starts on press,
  /// but the pill shows a recording only from here, so a tap shows the hint alone.
  @State private var holdConfirmed = false

  var body: some View {
    let enabled = state.canSendMessage
    // A view-once message has no caption and one item, and a text already in the field can still be
    // taken out. An edit writes a text only, whatever the composer holds to send
    let holdsViewOnce = state.viewOnce && !state.isEditing
    let takesText = enabled && !(holdsViewOnce && state.messageInput.isEmpty)
    // Edit mode writes a text only: what the composer holds to send waits for it to end
    let hasAttachments =
      !state.isEditing && (state.hasPendingAttachments || state.pendingVoiceNote != nil)
    let voiceLocked = state.voiceCapture.isLocked
    let recorderStarted = state.isRecordingVoice
    let isRecording = recorderStarted && (holdConfirmed || voiceLocked)
    let showsAttach = state.attachAvailability != .hidden
    // Fails closed: a whistle field keeps its keyboard rule until the row says otherwise
    let asksIncognito = ComposerKeyboard.asksIncognito(state)
    let voiceHint = ComposerVoiceHint.of(refusal: microphoneRefusal)
    let holdHintShown = state.showVoiceHoldHint && state.messageInput.isEmpty
    let holdHintAnimation: Animation =
      reduceMotion ? .easeOut(duration: 0.12) : .easeInOut(duration: 0.45)

    VStack(spacing: 0) {
      // The members the `@` at the end of the field can name, on the same glass as the field
      let suggestions = state.mentionSuggestions
      if state.mentionTrigger != nil {
        MentionSuggestionList(members: suggestions, onPick: actions.onPickMention)
          .glassFill(
            in: RoundedRectangle(cornerRadius: NyxDimensions.cornerRadiusXLarge, style: .circular)
          )
          .padding(.bottom, NyxDimensions.spacingSmall)
      }

      // The message the text will reply to, on the same glass as the field; the list's bottom
      // inset follows the composer's height, so the newest bubble stays clear of it
      if let editing = state.editing {
        EditBar(original: editing.original, onCancel: actions.onCancelEdit)
          .glassFill(
            in: RoundedRectangle(cornerRadius: NyxDimensions.cornerRadiusXLarge, style: .circular)
          )
          .padding(.bottom, NyxDimensions.spacingSmall)
      } else if let replyTo = state.replyingTo {
        ReplyBar(
          replyTo: replyTo, author: replyAuthorOf(replyTo, state: state),
          onCancel: actions.onCancelReply
        )
        .glassFill(
          in: RoundedRectangle(cornerRadius: NyxDimensions.cornerRadiusXLarge, style: .circular)
        )
        .padding(.bottom, NyxDimensions.spacingSmall)
      }

      // The preview of the draft's first link, on the same glass as the field; an attachment
      // message carries none, so the card gives way while something is held
      if let draft = state.composerLinkPreview {
        ComposerLinkPreview(
          host: LinkDetector.hostOf(draft.url), title: draft.preview?.title,
          pageDescription: draft.preview?.pageDescription,
          onDismiss: actions.onDismissLinkPreview
        )
        .glassFill(
          in: RoundedRectangle(cornerRadius: NyxDimensions.cornerRadiusXLarge, style: .circular)
        )
        .padding(.bottom, NyxDimensions.spacingSmall)
      }

      if hasAttachments {
        // What is about to be sent, on the same glass as the field. A voice note is a chip and a
        // line, each on its own glass; one balloon around both would be a tall pill, so only the
        // picks share a surface
        let strip = AttachmentSelectionStrip(
          items: state.pendingAttachments,
          onRemove: actions.onRemoveAttachment,
          onSendAsFileChange: actions.onSendAsFileChange,
          onEdit: actions.onEditAttachment,
          voiceNote: state.pendingVoiceNote,
          onRemoveVoiceNote: actions.onRemoveVoiceNote,
          voicePlayback: state.pendingVoicePlayback,
          onVoicePlay: actions.onVoiceDraftPlay,
          onVoiceSeek: actions.onVoiceDraftSeek,
          onVoiceSpeedCycle: actions.onVoiceSpeedCycle,
          offersSendAsFile: state.offersSendAsFile,
          viewOnceOffered: state.showsViewOnce, viewOnce: state.viewOnce,
          onViewOnceChange: actions.onViewOnceChange,
          warning: state.showsVoiceWarning ? L10n.string(.attachmentWhistleWarningVoice) : nil,
          surface: { chip, shape in
            // Inside the strip's own glass a second material renders darker and banded: the
            // chip takes the flat field fill and rim instead
            state.pendingVoiceNote == nil
              ? AnyView(
                chip
                  .background(
                    theme.colors.content.copy(alpha: GlassFieldStyle.fillAlpha), in: shape
                  )
                  .overlay {
                    shape.stroke(
                      theme.colors.content.copy(alpha: GlassFieldStyle.borderAlpha),
                      lineWidth: GlassFieldStyle.borderWidth)
                  })
              : AnyView(chip.glassFill(in: shape))
          }
        )
        if state.pendingVoiceNote == nil {
          strip
            .padding(.vertical, NyxDimensions.spacingSmall)
            .glassFill(
              in: RoundedRectangle(cornerRadius: NyxDimensions.cornerRadiusXLarge, style: .circular)
            )
            .padding(.bottom, NyxDimensions.spacingSmall)
        } else {
          strip
            .padding(.bottom, NyxDimensions.spacingSmall)
        }
      }

      // The "+" sits in the middle of a button wider than its glyph: this much before it and
      // after it puts the glyph as far from the text as from the edge of the field
      let attachMargin =
        NyxDimensions.composerAttachInset
        - (NyxDimensions.minTouchTarget - NyxDimensions.iconSizeMedium) / 2

      // The same for the bin of the recording strip, whose glyph stands where the "+" did
      let binMargin =
        NyxDimensions.composerAttachInset
        - (NyxDimensions.minTouchTarget - NyxDimensions.iconSizeSmall) / 2

      // Bottom, so the send slot stays level with the last line when the field grows
      HStack(alignment: .bottom, spacing: .ui(10)) {
        HStack(spacing: showsAttach && !isRecording ? attachMargin : .ui(10)) {
          if showsAttach && !isRecording {
            AttachButton(
              enabled: enabled && !holdsViewOnce && state.attachAvailability == .available,
              onClick: actions.onAttachClick, busy: state.isAddingAttachments)
          }

          // The field stays while the strip stands over it: taken out, it would drop the keyboard
          ZStack {
            ComposerTextView(
              text: Binding(get: { state.messageInput }, set: { onMessageChange($0) }),
              placeholder: L10n.string(
                hasAttachments ? .attachmentCaptionPlaceholder : .chatMessagePlaceholder),
              placeholderColor: theme.colors.contentSecondary, textColor: theme.colors.content,
              style: Self.fieldStyle.scaled(by: textScale),
              disablesAutocorrection: ComposerKeyboard.disablesAutocorrection(
                asksIncognito: asksIncognito),
              isEnabled: takesText, takesInput: !recorderStarted, isCovered: isRecording,
              onPasteImage: actions.onPasteAnimatedImage
            )
            .blocksThirdPartyKeyboards(asksIncognito)
            .background(PasteImageHook(onPaste: actions.onImagePaste))
            .background(FormatMenuHook())
            .disabled(!takesText)
            .focused(isFocused)
            .padding(.vertical, .ui(12))
            .frame(maxWidth: .infinity)

            if isRecording {
              VoiceRecordingIndicator(
                meter: voiceMeter, slideProgress: voiceSlide, locked: voiceLocked,
                onDiscard: actions.onVoiceCancel)
            }
          }
        }
        .opacity(holdHintShown ? 0 : 1)
        .animation(holdHintAnimation, value: holdHintShown)
        .padding(
          .leading,
          isRecording && voiceLocked
            ? binMargin
            : showsAttach && !isRecording ? attachMargin : NyxDimensions.paddingMedium
        )
        .padding(.trailing, .ui(14))
        .frame(minHeight: NyxDimensions.composerControlSize)
        // One shape for blur, fill and rim; the radius is Android's `GlassFieldShape`
        .glassFill(
          in: RoundedRectangle(cornerRadius: GlassFieldStyle.composerCornerRadius, style: .circular)
        )
        .overlay(alignment: .leading) {
          ComposerHoldHint(
            visible: holdHintShown, sweeps: !reduceMotion, animation: holdHintAnimation
          )
          .padding(
            .leading, showsAttach ? NyxDimensions.composerAttachInset : NyxDimensions.paddingMedium)
        }

        ZStack {
          if enabled && voiceLocked {
            GlassButton(
              "", size: .small, icon: .send,
              isRound: true, contentDescription: L10n.string(.attachmentVoiceSend),
              action: {
                VoiceHaptics.sent()
                actions.onVoiceSend()
              }
            )
            .frame(
              width: NyxDimensions.composerControlSize, height: NyxDimensions.composerControlSize
            )
            .transition(.opacity.combined(with: .scale))
          } else if enabled && state.canSendDraft {
            GlassButton(
              "", size: .small, icon: .send,
              isRound: true, contentDescription: L10n.string(.contentDescSendMessage),
              action: onSend
            )
            .accessibilityIdentifier(NyxTestTags.sendMessageFab)
            .modifier(ScheduleOnLongPress(action: state.canScheduleDraft ? onScheduleSend : nil))
            .accessibilityActions {
              if state.canScheduleDraft {
                Button(L10n.string(.scheduleSendAction), action: onScheduleSend)
              }
            }
            .frame(
              width: NyxDimensions.composerControlSize, height: NyxDimensions.composerControlSize
            )
            .transition(.opacity.combined(with: .scale))
          } else if enabled && state.showsVoiceRecorder {
            VoiceRecordButton(
              recording: isRecording,
              onPress: actions.onVoicePress,
              onRelease: actions.onVoiceRelease,
              onCancel: actions.onVoiceCancel,
              onSlide: { voiceSlide = $0 },
              onLockReached: {
                // The pill shows its closed padlock from here until it has faded
                voiceLockSlide = 1
                voiceLocking = true
              },
              onLock: { actions.onVoiceLock() },
              onLockSlide: { voiceLockSlide = $0 }
            )
            .transition(.opacity.combined(with: .scale))
          }
        }
        .background {
          if isRecording {
            VoiceLockPill(progress: voiceLockSlide, locked: voiceLocked || voiceLocking)
          }
        }
        .background {
          if let onSendSlotFrame {
            Color.clear.onGeometryChange(
              for: CGRect.self, of: { $0.frame(in: .global) }, action: onSendSlotFrame)
          }
        }
        .animation(.easeInOut(duration: 0.2), value: isRecording)
        .onChange(of: recorderStarted) { _, started in
          if !started {
            voiceLockSlide = 0
            voiceLocking = false
          }
        }
        .animation(.easeInOut(duration: 0.15), value: enabled && state.canSendDraft)
        .animation(.easeInOut(duration: 0.15), value: voiceLocked)
      }

      // No running counter: the reason shows only once a whistle draft passes the limit
      if let limit = state.messageLimit, state.isMessageOverLimit || state.messageTooLong {
        ComposerLimitFooter(characterLimit: limit)
      }

      if let voiceHint {
        ComposerHintFooter(
          text: voiceHint.text, actionLabel: voiceHint.actionLabel,
          onAction: actions.onAllowMicrophone)
      }
    }
    .padding(.horizontal, .ui(12))
    .padding(.vertical, .ui(15))
    .task(id: recorderStarted) {
      holdConfirmed = false
      guard recorderStarted else { return }
      try? await Task.sleep(for: Self.holdConfirmDelay)
      holdConfirmed = !Task.isCancelled
    }
  }
}

/// The long press on Send, attached only where the draft can be scheduled, so a held Send
/// elsewhere is a plain press.
private struct ScheduleOnLongPress: ViewModifier {
  let action: (() -> Void)?

  @ViewBuilder
  func body(content: Content) -> some View {
    if let action {
      content.onLongPressGesture(perform: action)
    } else {
      content
    }
  }
}

extension ChatComposer {
  /// The composer of `viewModel`'s conversation: its state, and its draft and Send as the field's
  /// and the button's handlers.
  @MainActor
  init(
    viewModel: ChatViewModel, isFocused: FocusState<Bool>.Binding, actions: ChatComposerActions,
    microphoneRefusal: MicrophoneRefusal?
  ) {
    self.init(
      state: viewModel.state, isFocused: isFocused, actions: actions,
      voiceMeter: viewModel.voiceMeter, microphoneRefusal: microphoneRefusal,
      onMessageChange: viewModel.updateMessageInput,
      onSend: viewModel.sendMessage, onScheduleSend: viewModel.onScheduleDraftSheetRequested)
  }
}

/// The mic's line under the composer: why the microphone is needed while it is refused, with the
/// action that asks again or opens Settings. nyx-android's `voiceHint` and the footer's `actionLabel`.
struct ComposerVoiceHint: Equatable {
  let text: String
  let actionLabel: String?

  static func of(refusal: MicrophoneRefusal?) -> ComposerVoiceHint? {
    guard let refusal else { return nil }
    return ComposerVoiceHint(
      text: L10n.string(.attachmentVoicePermissionMessage),
      actionLabel: L10n.string(
        refusal == .askAgain
          ? .attachmentVoicePermissionAllow : .attachmentVoicePermissionSettings))
  }
}

/// "Hold to record" after a tap on the mic, drawn over the pill's "+" and placeholder: it sweeps
/// in from the start edge and out back towards it, or only fades where motion is reduced.
private struct ComposerHoldHint: View {
  let visible: Bool
  let sweeps: Bool
  let animation: Animation

  @Environment(\.nyxTheme) private var theme
  @Environment(\.messageTextScale) private var textScale

  var body: some View {
    let text = L10n.string(.attachmentVoiceHoldHint)
    Text(text)
      .nyxTextStyle(ChatComposer.fieldStyle.scaled(by: textScale))
      .foregroundStyle(theme.colors.contentSecondary)
      .lineLimit(1)
      .padding(.trailing, .ui(14))
      .modifier(HoldHintReveal(progress: visible ? 1 : 0, sweeps: sweeps))
      .animation(animation, value: visible)
      .allowsHitTesting(false)
      .accessibilityHidden(!visible)
      .onChange(of: visible) { _, visible in
        if visible { PoliteAnnouncement.post(text) }
      }
  }
}

/// Reveals its content from its leading edge as `progress` goes from 0 to 1, the edge fading over
/// half the width; without `sweeps` it is a plain fade.
private struct HoldHintReveal: ViewModifier {
  var progress: CGFloat
  let sweeps: Bool

  @Environment(\.layoutDirection) private var layoutDirection

  var animatableData: CGFloat {
    get { progress }
    set { progress = newValue }
  }

  func body(content: Content) -> some View {
    if sweeps {
      content.mask {
        GeometryReader { geometry in
          let width = max(geometry.size.width, 1)
          let soft = width / 2
          let edge = progress * (width + soft)
          let flipped = layoutDirection == .rightToLeft
          LinearGradient(
            colors: [.black, .clear],
            startPoint: UnitPoint(x: (flipped ? width - edge + soft : edge - soft) / width, y: 0.5),
            endPoint: UnitPoint(x: (flipped ? width - edge : edge) / width, y: 0.5))
        }
      }
    } else {
      content.opacity(progress)
    }
  }
}

/// A line of explanation under the composer, on the field's glass: the reason a disabled attach
/// control gives when tapped, or why the microphone is
/// needed, with `actionLabel` to ask for it again. It is raised by a tap that moves focus nowhere,
/// so it is spoken as it appears.
private struct ComposerHintFooter: View {
  let text: String
  var actionLabel: String?
  var onAction: () -> Void = {}

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(text)
        .nyxTextStyle(NyxTypography.bodySmall)
        .foregroundStyle(
          theme.colorScheme.onBackground.copy(alpha: AttachmentDefaults.supportingAlpha))
      if let actionLabel {
        Button(action: onAction) {
          Text(actionLabel)
            .nyxTextStyle(NyxTypography.bodyMedium)
            .foregroundStyle(theme.colorScheme.onBackground)
            .frame(minHeight: NyxDimensions.minTouchTarget, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(NyxPressStyle())
      }
    }
    .padding(.horizontal, NyxDimensions.paddingMedium)
    .padding(.vertical, NyxDimensions.paddingSmall)
    .glassFill(in: RoundedRectangle(cornerRadius: .ui(50), style: .circular))
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.top, NyxDimensions.spacingSmall)
    .onAppear { PoliteAnnouncement.post(text) }
    .onChange(of: text) { _, text in PoliteAnnouncement.post(text) }
  }
}

/// The reason a whistle draft over the limit cannot leave (`docs/protocols/whistles.md`, "Messages,
/// receipts and the ratchet"), shown only while it is over. The list scrolls behind the composer,
/// so the text sits on the field's glass rather than straight on whatever bubble passes underneath.
private struct ComposerLimitFooter: View {
  let characterLimit: Int

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    Text(L10n.string(.whistlesThreadErrorTooLong, characterLimit))
      .nyxTextStyle(NyxTypography.bodySmall)
      .foregroundStyle(theme.colorScheme.error.color)
      // Appears while typing or on Send, neither of which moves focus to it: without this the
      // reason the message cannot go is never spoken
      .onAppear {
        PoliteAnnouncement.post(L10n.string(.whistlesThreadErrorTooLong, characterLimit))
      }
      .padding(.horizontal, NyxDimensions.paddingMedium)
      .padding(.vertical, NyxDimensions.paddingSmall)
      .glassFill(in: RoundedRectangle(cornerRadius: .ui(50), style: .circular))
      .frame(maxWidth: .infinity, alignment: .trailing)
      .padding(.top, NyxDimensions.spacingSmall)
  }
}
