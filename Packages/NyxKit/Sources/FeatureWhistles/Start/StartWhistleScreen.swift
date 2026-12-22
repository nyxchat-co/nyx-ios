import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// The form that opens a whistle: an honest account of what this hides, and the first message.
///
/// The notice comes before the field on purpose. Everything it says is true whether the source
/// reads it or not, but the one moment it can still change a decision is before the text exists.
///
/// Once the whistle is open the screen calls `onWhistleOpened` with its conversation's id, for the
/// composition root to show the conversation and drop the directory, the detail and the form from
/// the stack; the back button and VoiceOver's escape gesture call `onBack`. The screen draws its
/// own header, so it hides the navigation bar. It keeps the first view model it is given and
/// starts it as it first appears (`StartWhistleViewModel.onAppear()`, Android's `init`).
public struct StartWhistleScreen: View {
  @State private var viewModel: StartWhistleViewModel
  private let onWhistleOpened: (String) -> Void
  private let onBack: () -> Void

  public init(
    viewModel: StartWhistleViewModel,
    onWhistleOpened: @escaping (String) -> Void,
    onBack: @escaping () -> Void
  ) {
    _viewModel = State(initialValue: viewModel)
    self.onWhistleOpened = onWhistleOpened
    self.onBack = onBack
  }

  public var body: some View {
    StartWhistleContent(state: viewModel.state, actions: StartWhistleActions(viewModel: viewModel))
      .onAppear { viewModel.onAppear() }
      .task {
        for await event in viewModel.events {
          switch event {
          case .navigateToChat(let conversationId): onWhistleOpened(conversationId)
          case .navigateBack: onBack()
          }
        }
      }
  }
}

/// What the form's controls call: the view model's handlers, or nothing in a preview.
@MainActor
struct StartWhistleActions {
  var onBack: () -> Void = {}
  var onMessageChange: (String) -> Void = { _ in }
  var onSend: () -> Void = {}
  var onRetryLoad: () -> Void = {}

  init() {}

  init(viewModel: StartWhistleViewModel) {
    onBack = viewModel.onBackClicked
    onMessageChange = viewModel.onMessageChanged
    onSend = viewModel.onSendClicked
    onRetryLoad = viewModel.onRetryLoad
  }
}

/// What the form's text says about the state: the validation, the send failure and the
/// button.
struct StartWhistleTexts: Hashable {
  /// Why Send did nothing, or why it cannot go, or nil.
  let validation: String?
  /// Why the last attempt failed, or nil.
  let sendError: String?
  /// Whether the inactive organisation's explanation shows above the button.
  let showsInactiveExplanation: Bool
  /// "Send" or "Sending…".
  let sendLabel: String

  init(_ state: StartWhistleUiState) {
    // Over the limit Send is disabled, so the reason shows as soon as the text passes it
    validation = (state.isOverLimit ? .tooLong : state.validation).map { validation in
      switch validation {
      case .empty: L10n.string(.whistlesStartErrorEmpty)
      case .tooLong: L10n.string(.whistlesStartErrorTooLong, state.maxCharacters)
      }
    }
    sendError = state.sendError.map { L10n.string($0.openMessageKey) }
    showsInactiveExplanation = !state.organizationActive && state.showForm
    sendLabel = L10n.string(state.isSending ? .whistlesStartSending : .whistlesStartSend)
  }
}

/// Which body the form draws under its header.
enum StartWhistleRenderPath: Hashable {
  case loading
  case loadError
  case form

  init(_ state: StartWhistleUiState) {
    if state.isLoadingOrganization {
      self = .loading
    } else if state.showLoadError {
      self = .loadError
    } else {
      self = .form
    }
  }
}

/// `StartWhistleScreen` drawn from a state, so a preview can show any.
struct StartWhistleContent: View {
  let state: StartWhistleUiState
  let actions: StartWhistleActions
  @Environment(\.nyxTheme) private var theme
  /// The safe area's insets, which the top spacing is measured against.
  @State private var safeAreaInsets = EdgeInsets()
  @State private var isTitleGone = false

  var body: some View {
    let texts = StartWhistleTexts(state)
    VStack(spacing: 0) {
      BackHeader(
        topSafeAreaInset: safeAreaInsets.top, title: L10n.string(.whistlesStartTitle),
        showsTitle: isTitleGone, onBack: actions.onBack
      )
      .background(theme.colorScheme.background.color)

      // Send floats over the bottom, so the keyboard lifts it with the page; the form scrolls
      // under it, with no band or fade of its own, and ends in room as tall as the button area.
      ZStack {
        switch StartWhistleRenderPath(state) {
        case .loading:
          WhistleSpinner()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loadError:
          if let error = state.loadError {
            ErrorState(
              title: L10n.string(.errorStateOrgTitle),
              message: L10n.string(error.organizationMessageKey),
              onRetry: error.isRetryable ? actions.onRetryLoad : nil)
          }
        case .form:
          StartWhistleForm(
            state: state, texts: texts, actions: actions, isTitleGone: $isTitleGone)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      .floatingBottomAction(isVisible: state.showForm) {
        SendFooter(state: state, texts: texts, onSend: actions.onSend)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background(theme.colorScheme.background.color.ignoresSafeArea())
    .onGeometryChange(for: EdgeInsets.self, of: \.safeAreaInsets) { safeAreaInsets = $0 }
    .toolbar(.hidden, for: .navigationBar)
    .accessibilityAction(.escape, actions.onBack)
  }
}

/// The title, the notice, the message and the language.
struct StartWhistleForm: View {
  static let messageFieldID = "message"
  let state: StartWhistleUiState
  let texts: StartWhistleTexts
  let actions: StartWhistleActions
  @Binding var isTitleGone: Bool

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: NyxDimensions.spacingLarge) {
          VStack(alignment: .leading, spacing: NyxDimensions.pinTitleSubtitleGap) {
            Text(L10n.string(.whistlesStartTitle))
              .nyxTextStyleInLineBox(NyxTypography.displayMedium)
              .foregroundStyle(theme.colorScheme.onBackground)
              .accessibilityAddTraits(.isHeader)
              .scrollsIntoTitleBar($isTitleGone)
            Text(L10n.string(.whistlesStartSubtitle, state.organizationName))
              .nyxTextStyleInLineBox(NyxTypography.titleSmall)
              .foregroundStyle(
                theme.colorScheme.onBackground.copy(alpha: WhistleDefaults.secondaryAlpha))
          }

          AnonymityNotice()

          MessageField(
            message: state.message, texts: texts, onMessageChange: actions.onMessageChange
          )
          .id(Self.messageFieldID)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
        .padding(.top, NyxDimensions.spacingSmall)
        .padding(.bottom, NyxDimensions.paddingLarge)
      }
      .scrollDismissesKeyboard(.interactively)
      // Once the keyboard is up, the field is lifted clear of Send
      .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification))
      { _ in
        withAnimation { proxy.scrollTo(Self.messageFieldID, anchor: .bottom) }
      }
    }
  }
}

/// What Whistles actually hides, stated plainly.
///
/// The third paragraph is the one that costs something to say: the mediator can link a device to
/// the organisation it whistled to. `docs/protocols/whistles.md`, "Handshake messages" says to
/// state it without softening, so it sits in the same card as the reassuring parts rather than
/// behind a "learn more".
struct AnonymityNotice: View {
  @Environment(\.nyxTheme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: NyxDimensions.spacingSmall) {
      Text(L10n.string(.whistlesAnonymityNoticeTitle))
        .nyxTextStyleInLineBox(NyxTypography.titleMedium)
        .foregroundStyle(theme.colorScheme.onSurface)
        .accessibilityAddTraits(.isHeader)
      Text(L10n.string(.whistlesAnonymityNotice))
        .nyxTextStyleInLineBox(NyxTypography.bodyMedium)
        .foregroundStyle(theme.colorScheme.onSurface.copy(alpha: WhistleDefaults.secondaryAlpha))
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(NyxDimensions.paddingMedium)
    .whistleGlassCard()
  }
}

/// The first message, and whatever is wrong with it.
///
/// There is no running character counter: the limit is far above any real first message, so a line
/// saying so shows only once the text passes it (Send is disabled then). The field's own label
/// names what is being written. The validation is spoken at once, as it is raised by pressing
/// Send, which moves focus nowhere.
///
/// The field asks for no autocorrection and capitalises sentences, as Android's does. iOS has no
/// request that keeps a keyboard from learning what is typed in a plain field (Android's
/// `NoPersonalizedLearning`), as parity.md says.
struct MessageField: View {
  let message: String
  let texts: StartWhistleTexts
  let onMessageChange: (String) -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    let label = L10n.string(.whistlesStartFirstMessageLabel)
    VStack(alignment: .leading, spacing: NyxDimensions.spacingSmall) {
      Text(label)
        .nyxTextStyleInLineBox(NyxTypography.titleMedium)
        .foregroundStyle(theme.colorScheme.onBackground)

      // A whistle's first message is always typed without the keyboards of other apps
      GlassTextField(
        placeholder: L10n.string(.whistlesStartFirstMessageHint),
        text: Binding(get: { message }, set: { onMessageChange($0) }),
        label: label,
        error: texts.validation,
        axis: .vertical,
        lineLimit: 12,
        minHeight: NyxDimensions.whistleMessageFieldMinHeight - 2 * NyxDimensions.paddingMedium,
        capitalization: .sentences,
        autocorrects: false,
        blocksKeyboards: true,
        identifier: NyxTestTags.startWhistleMessage
      )
    }
  }
}

/// Send, and whatever stopped the last attempt.
///
/// The failure sits above the button rather than replacing it: the message is still in the field,
/// and the next thing the source wants is to try again.
struct SendFooter: View {
  let state: StartWhistleUiState
  let texts: StartWhistleTexts
  let onSend: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: NyxDimensions.spacingSmall) {
      if let sendError = texts.sendError {
        Text(sendError)
          .nyxTextStyleInLineBox(NyxTypography.bodySmall)
          .foregroundStyle(theme.colorScheme.error)
          .liveRegion(sendError, .assertive)
      }

      if texts.showsInactiveExplanation {
        let explanation = L10n.string(.whistlesOrgInactiveExplanation)
        Text(explanation)
          .nyxTextStyleInLineBox(NyxTypography.bodySmall)
          .foregroundStyle(
            theme.colorScheme.onBackground.copy(alpha: WhistleDefaults.secondaryAlpha)
          )
          .liveRegion(explanation, .polite)
      }

      WhistleWideButton(text: texts.sendLabel, enabled: state.canSend, action: onSend)
        .accessibilityIdentifier(NyxTestTags.startWhistleSend)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private enum StartWhistlePreview {
  static func state(
    message: String = "", active: Bool = true,
    validation: StartWhistleValidation? = nil, sendError: WhistleError? = nil
  ) -> StartWhistleUiState {
    StartWhistleUiState(
      isLoadingOrganization: false, organizationName: "Demo News",
      organizationDid: "did:peer:org_demo_news", organizationActive: active, message: message,
      sendError: sendError, validation: validation)
  }
}

#Preview("StartWhistleScreen") {
  StartWhistleContent(
    state: StartWhistlePreview.state(message: "I have documents."),
    actions: StartWhistleActions()
  )
  .nyxTheme()
}

#Preview("StartWhistleScreen, empty") {
  StartWhistleContent(
    state: StartWhistlePreview.state(validation: .empty), actions: StartWhistleActions()
  )
  .nyxTheme()
}

#Preview("StartWhistleScreen, inactive") {
  StartWhistleContent(
    state: StartWhistlePreview.state(message: "Hello", active: false, sendError: .orgInactive),
    actions: StartWhistleActions()
  )
  .nyxTheme()
}

#Preview("StartWhistleScreen, load error") {
  StartWhistleContent(
    state: StartWhistleUiState(isLoadingOrganization: false, loadError: .orgNotListed),
    actions: StartWhistleActions()
  )
  .nyxTheme()
}
