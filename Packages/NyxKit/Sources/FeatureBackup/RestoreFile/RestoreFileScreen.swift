import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI
import UniformTypeIdentifiers

/// Onboarding, after the PIN: pick a backup file, type its recovery phrase, restore: nyx-android's
/// `RestoreFileScreen`.
///
/// The file is picked with the system's document picker (`fileImporter`, any data file), and what
/// it returns is a security-scoped URL, which `makeInput` turns into the view model's
/// `BackupInput`. The view model's `goHome` and `goWelcome` are `onHome` and `onWelcome`, which
/// replace the back stack, as Android's `navigateAndClearStack`; "Back" is the view model's
/// `onCancelClicked()`.
public struct RestoreFileScreen: View {
  @State private var viewModel: RestoreFileViewModel
  @State private var phrase = ""
  @State private var isPickingFile = false
  private let makeInput: @MainActor (URL) -> any BackupInput
  private let onHome: () -> Void
  private let onWelcome: () -> Void

  public init(
    viewModel: RestoreFileViewModel,
    makeInput: @escaping @MainActor (URL) -> any BackupInput,
    onHome: @escaping () -> Void,
    onWelcome: @escaping () -> Void
  ) {
    _viewModel = State(initialValue: viewModel)
    self.makeInput = makeInput
    self.onHome = onHome
    self.onWelcome = onWelcome
  }

  public var body: some View {
    let state = viewModel.state
    let restoring = Self.isRestoring(state.phase)
    BackupScaffold(
      title: L10n.string(.backupRestoreTitle),
      subtitle: L10n.string(.backupRestoreSubtitle),
      onBack: restoring ? nil : { viewModel.onCancelClicked() }
    ) {
      // A warning, not a gate: the restore goes on
      if viewModel.showNoScreenLockWarning {
        NoScreenLockCard()
      }
      phaseContent(state)
    }
    .floatingBottomAction(isVisible: !restoring) { bottomAction(state.phase) }
    .keepScreenOn(restoring)
    .fileImporter(isPresented: $isPickingFile, allowedContentTypes: [.data], onCompletion: imported)
    .task { await followEvents() }
  }

  @ViewBuilder
  private func bottomAction(_ phase: RestoreFilePhase) -> some View {
    if phase == .passphrase {
      VStack(spacing: NyxDimensions.buttonGap) {
        GlassButton(
          L10n.string(.backupRestoreAction), size: .large, fillsWidth: true, fitsOneLine: true
        ) {
          // A typo stays in the field to be fixed; only a started restore clears it
          if viewModel.onRestoreClicked(typed: phrase) { phrase = "" }
        }
        FlatButton(
          L10n.string(.backupRestoreChooseOtherFile), size: .medium, fillsWidth: true,
          fitsOneLine: true, action: viewModel.onChooseFileClicked)
      }
    } else {
      GlassButton(
        L10n.string(.backupRestoreChooseFile), size: .large, fillsWidth: true, fitsOneLine: true,
        action: viewModel.onChooseFileClicked)
    }
  }

  private func imported(_ result: Result<URL, any Error>) {
    switch result {
    case .success(let url): viewModel.onFileChosen(makeInput(url))
    case .failure: viewModel.onFileChosen(nil)
    }
  }

  private func followEvents() async {
    for await event in viewModel.events.stream {
      switch event {
      case .openPicker: isPickingFile = true
      case .goHome: onHome()
      case .goWelcome: onWelcome()
      }
    }
  }

  @ViewBuilder
  private func phaseContent(_ state: RestoreFileUiState) -> some View {
    switch state.phase {
    case .pickFile:
      // Devices linked after the backup was made are retired by the restore (navia's
      // `docs/protocol.md`, 7.6)
      SecondaryText(L10n.string(.backupRestoreRelinkNote), style: NyxTypography.bodyMedium)
    case .passphrase:
      passphraseStep(state)
    case .restoring(let bytes):
      ProgressPanel(message: L10n.string(.backupRestoreProgress), bytes: bytes)
    }
  }

  /// Whether the archive is being restored.
  static func isRestoring(_ phase: RestoreFilePhase) -> Bool {
    if case .restoring = phase { return true }
    return false
  }

  /// What the phrase's field says is wrong: the passphrase, else the problem.
  static func errorText(for state: RestoreFileUiState) -> String? {
    if state.wrongPassphrase {
      return L10n.string(BackupFailureText.key(for: .wrongPassphrase))
    }
    return state.problem.map(message(for:))
  }

  private func passphraseStep(_ state: RestoreFileUiState) -> some View {
    Group {
      SecondaryText(L10n.string(.backupRestoreFileChosen), style: NyxTypography.bodyLarge)
      GlassTextField(
        placeholder: L10n.string(.backupRestorePhraseLabel),
        text: $phrase,
        error: Self.errorText(for: state),
        axis: .vertical,
        lineLimit: 6,
        minHeight: 3 * GlassFieldStyle.textStyle.lineHeight,
        keyboardType: .asciiCapable,
        capitalization: .never,
        autocorrects: false,
        blocksKeyboards: true,
        submitLabel: .return)
      SuggestionRow(
        words: Self.suggestionWords(for: phrase) { viewModel.suggestions(for: $0) },
        onPick: { phrase = Self.completing(phrase, with: $0) })
    }
  }

  /// The fewest letters of a word that are worth completing.
  private static let minPrefix = 2

  /// The word being typed: what follows the last white space of `text`.
  private static func lastToken(of text: String) -> Substring {
    text[(text.lastIndex(where: \.isWhitespace).map(text.index(after:)) ?? text.startIndex)...]
  }

  static func suggestionWords(
    for text: String, from suggestions: (String) -> [String]
  ) -> [String] {
    let token = lastToken(of: text)
    return token.count >= minPrefix ? suggestions(String(token)) : []
  }

  /// `text` with the word being typed replaced by `word` and a space.
  static func completing(_ text: String, with word: String) -> String {
    String(text[..<lastToken(of: text).startIndex]) + word + " "
  }

  static func message(for problem: PhraseProblem) -> String {
    switch problem {
    case .wordCount: L10n.string(.backupRestoreErrorWordCount)
    case .unknownWord(let position): L10n.string(.backupRestoreErrorUnknownWord, position)
    case .checksum: L10n.string(.backupRestoreErrorChecksum)
    }
  }
}

/// Completions of the word being typed; a tap puts the word in its place.
private struct SuggestionRow: View {
  let words: [String]
  let onPick: (String) -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    if !words.isEmpty {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: NyxDimensions.spacingSmall) {
          ForEach(words, id: \.self) { word in
            Button {
              onPick(word)
            } label: {
              Text(word)
                .nyxTextStyleInLineBox(NyxTypography.bodyMedium)
                .foregroundStyle(theme.colorScheme.onBackground)
                .padding(.horizontal, NyxDimensions.paddingSmall + 4)
                .padding(.vertical, NyxDimensions.spacingSmall)
                .frame(minHeight: NyxDimensions.minTouchTarget)
                .overlay(
                  Capsule().strokeBorder(
                    theme.colorScheme.onSurface.copy(alpha: SettingsDefaults.borderAlpha).color,
                    lineWidth: NyxDimensions.borderWidthThin))
            }
            .buttonStyle(.plain)
          }
        }
      }
    }
  }
}
