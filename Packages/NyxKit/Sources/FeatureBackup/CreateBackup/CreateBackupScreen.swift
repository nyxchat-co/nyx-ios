import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// Settings, Backup and transfer, Create backup file.
///
/// The words the user types to confirm the phrase are the confirmation step's own state, which
/// goes with the step. The view model's request for a file is answered with `makeOutput`, which
/// gives the file the archive is written to (the app's: a document of the export directory); the
/// document picker then offers it, once it is complete. "Back" and "Done" call `onBack`, Android's
/// `navigateUp()`; on the confirmation, "Back" returns to the phrase.
public struct CreateBackupScreen: View {
  @State private var viewModel: CreateBackupViewModel
  private let makeOutput: @MainActor (String) -> any BackupOutput
  private let onBack: () -> Void

  @State private var typed: [Int: String] = [:]

  @Environment(\.scenePhase) private var scenePhase

  public init(
    viewModel: CreateBackupViewModel,
    makeOutput: @escaping @MainActor (String) -> any BackupOutput,
    onBack: @escaping () -> Void
  ) {
    _viewModel = State(initialValue: viewModel)
    self.makeOutput = makeOutput
    self.onBack = onBack
  }

  public var body: some View {
    let state = viewModel.state
    BackupScaffold(
      title: L10n.string(.backupCreateTitle),
      subtitle: L10n.string(.backupCreateSubtitle),
      onBack: back(from: state.phase)
    ) {
      switch state.phase {
      case .form: form(state)
      case .phrase:
        PhraseStep(words: viewModel.phraseWords)
      case .confirm(let positions, let wrong):
        ConfirmStep(positions: positions, wrong: wrong, typed: $typed)
      case .working(let bytes): working(bytes)
      case .done(let summary): done(summary)
      case .failed: failed
      }
    }
    .floatingBottomAction(isVisible: hasBottomAction(state.phase)) {
      bottomAction(state.phase)
    }
    .keepScreenOn(Self.keepsScreenOn(state.phase))
    .pinStepUp(viewModel.stepUp)
    .onChange(of: isOutcomeShown(state.phase), initial: true) { _, shown in
      if shown { viewModel.onOutcomeShown() }
    }
    .onChange(of: isConfirm(state.phase)) { _, isConfirm in
      if !isConfirm { typed = [:] }
    }
    .task {
      for await event in viewModel.events.stream {
        switch event {
        case .chooseFile(let fileName):
          viewModel.onFileChosen(output: makeOutput(fileName))
        }
      }
    }
  }

  /// How the write ended is on a screen the user can see: the one a lock cleared first stays for
  /// the next visit.
  private func isOutcomeShown(_ phase: CreateBackupPhase) -> Bool {
    switch phase {
    case .done, .failed: scenePhase == .active
    default: false
    }
  }

  /// A sleeping screen would lock the app and drop the phrase, so it stays on from the phrase to
  /// the end of the write; the view model wipes an untouched phrase after a few minutes, which
  /// ends the flag with it.
  static func keepsScreenOn(_ phase: CreateBackupPhase) -> Bool {
    switch phase {
    case .phrase, .confirm, .working: true
    case .form, .done, .failed: false
    }
  }

  /// The arrow's action: cancel while the file is written, and the phrase on the confirmation.
  private func back(from phase: CreateBackupPhase) -> (() -> Void)? {
    switch phase {
    case .working: return { viewModel.onCancelClicked() }
    case .confirm: return { viewModel.onBackToPhrase() }
    default: return onBack
    }
  }

  private func isConfirm(_ phase: CreateBackupPhase) -> Bool {
    if case .confirm = phase { true } else { false }
  }

  private func hasBottomAction(_ phase: CreateBackupPhase) -> Bool {
    if case .working = phase { false } else { true }
  }

  @ViewBuilder
  private func bottomAction(_ phase: CreateBackupPhase) -> some View {
    switch phase {
    case .form:
      GlassButton(
        L10n.string(.backupCreateStart), size: .large, fillsWidth: true,
        action: viewModel.onStartClicked)
    case .phrase:
      GlassButton(
        L10n.string(.backupPhraseSavedAction), size: .large, fillsWidth: true,
        action: { viewModel.onPhraseSaved() })
    case .confirm(let positions, _):
      VStack(spacing: NyxDimensions.buttonGap) {
        GlassButton(
          L10n.string(.backupCreateAction), size: .large, fillsWidth: true, fitsOneLine: true
        ) {
          viewModel.onConfirmClicked(typed: ConfirmStep.words(typed, count: positions.count))
        }
        FlatButton(
          L10n.string(.backupConfirmBack), size: .medium, fillsWidth: true, fitsOneLine: true,
          action: viewModel.onBackToPhrase)
      }
    case .done:
      GlassButton(
        L10n.string(.backupActionDone), size: .large, fillsWidth: true, action: onBack)
    case .failed:
      GlassButton(
        L10n.string(.backupActionTryAgain), size: .large, fillsWidth: true,
        action: viewModel.onTryAgain)
    case .working:
      EmptyView()
    }
  }

  private func form(_ state: CreateBackupUiState) -> some View {
    Group {
      SettingsToggleRow(
        label: L10n.string(.backupCreateIncludeMedia),
        checked: state.includeMedia,
        onCheckedChange: viewModel.onIncludeMediaChanged,
        onToggleLabel: L10n.string(.backupCreateIncludeMedia),
        toggleStateDescription: L10n.string(state.includeMedia ? .backupStateOn : .backupStateOff),
        supportingText: L10n.string(.backupCreateIncludeMediaDescription)
      )
    }
  }

  private func working(_ bytes: Int64) -> some View {
    Group {
      ProgressPanel(message: L10n.string(.backupCreateProgress), bytes: bytes)
    }
  }

  private func done(_ summary: BackupSummary) -> some View {
    Group {
      VStack(alignment: .leading, spacing: NyxDimensions.spacingSmall) {
        BodyText(L10n.string(.backupCreateDoneTitle), style: NyxTypography.titleLarge)
        if summary.incomplete { ErrorLine(L10n.string(.backupCreateDoneIncomplete)) }
        SecondaryText(L10n.string(.backupCreateDoneMessage), style: NyxTypography.bodyLarge)
      }
    }
  }

  private var failed: some View {
    Group {
      ErrorLine(L10n.string(.backupCreateErrorIo))
    }
  }
}

/// The recovery phrase to write down, with Copy.
private struct PhraseStep: View {
  let words: [String]

  @Environment(\.inAppNotifier) private var notifier

  var body: some View {
    Group {
      BodyText(L10n.string(.backupPhraseTitle), style: NyxTypography.titleLarge)
      PhraseGrid(words: words)
      SecondaryText(L10n.string(.backupCreateNoRecovery))
      FlatButton(
        L10n.string(.backupPhraseCopy),
        size: .medium,
        fillsWidth: true
      ) {
        SensitivePasteboard.copy(words.joined(separator: " "))
        notifier?.show(.backupPhraseCopied)
      }
    }
  }
}

/// The words asked for at `positions`. What is typed is never saved: the screen drops it when the
/// step ends.
struct ConfirmStep: View {
  let positions: [Int]
  let wrong: Bool
  @Binding var typed: [Int: String]

  @FocusState private var focused: Int?
  @Environment(\.backupScrollTo) private var scrollTo

  /// The typed words in field order, an untouched field being empty.
  static func words(_ typed: [Int: String], count: Int) -> [String] {
    (0..<count).map { typed[$0] ?? "" }
  }

  /// The field that takes focus when `index` is submitted: the next one, none after the last.
  static func nextFocus(after index: Int, of count: Int) -> Int? {
    index + 1 < count ? index + 1 : nil
  }

  static func submitLabel(at index: Int, of count: Int) -> SubmitLabel {
    nextFocus(after: index, of: count) == nil ? .done : .next
  }

  var body: some View {
    Group {
      SecondaryText(L10n.string(.backupConfirmInstructions), style: NyxTypography.bodyLarge)
      ForEach(positions.indices, id: \.self) { index in
        GlassTextField(
          placeholder: L10n.string(.backupConfirmWordLabel, positions[index]),
          text: Binding(get: { typed[index] ?? "" }, set: { typed[index] = $0 }),
          isError: wrong,
          keyboardType: .asciiCapable,
          capitalization: .never,
          autocorrects: false,
          blocksKeyboards: true,
          submitLabel: Self.submitLabel(at: index, of: positions.count),
          onSubmit: { focused = Self.nextFocus(after: index, of: positions.count) },
          focusIndex: ($focused, index)
        )
        .id(index)
      }
      if wrong { ErrorLine(L10n.string(.backupConfirmError)) }
    }
    .onChange(of: focused) { _, index in
      if let index { scrollTo(index) }
    }
  }
}
