import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// The New Contact screen.
///
/// The back button and the title over the three tabs, Contacts, Scan code and Generate code, and
/// the tab's content: the contacts grouped by letter, `QrScanSection` or `QrGenerateSection`. On
/// the Contacts tab, once a contact is selected, Start opens a chat with them.
///
/// Navigation is the caller's: the back button calls `onBack`, Android's `navigateUp()`, as does
/// VoiceOver's escape gesture, and Start's chat goes to `onOpenChat` with the conversation's id.
/// The screen draws its own header, as Android has no app bar here, so it hides the navigation
/// bar. The Scan code tab's camera and modals come from the caller too (`QrScanSection`), except
/// "Add <name>?" for an invite link, which the screen draws over its own content.
///
/// The screen calls the view model's `onAppear()` as it appears, which loads the contacts.
public struct NewContactScreen: View {
  @Environment(\.nyxTheme) private var theme
  /// The header's height, `Modifier.height(52.dp)`.
  static let headerHeight: CGFloat = .ui(52)

  /// The title: Bricolage Grotesque 24 at -1.2.
  static let titleStyle = NyxTypography.ambient.merging(
    fontFamily: .bricolageGrotesque, fontWeight: .normal, fontSize: .ui(24),
    letterSpacing: .ui(-1.2))
  /// A group's letter: Bricolage Grotesque 14, light, at -0.7.
  static let letterStyle = NyxTypography.ambient.merging(
    fontFamily: .bricolageGrotesque, fontWeight: .light, fontSize: .ui(14), letterSpacing: .ui(-0.7)
  )

  @State private var viewModel: NewContactViewModel
  @State private var qrScanViewModel: QrScanViewModel
  @State private var qrGenerateViewModel: QrGenerateViewModel
  /// Whether the sheet where a one-time word code is entered is up, over either code tab.
  @State private var showCodeEntry = false
  @Environment(\.inAppNotifier) private var notifier
  private let camera: any QrCodeCamera
  private let isAppLocked: Bool
  private let isAnyModalVisible: Bool
  private let showInviteModal: (String, @escaping @MainActor (String) async -> Void) -> Void
  private let onInviteSent: () -> Void
  private let onBack: () -> Void
  private let onOpenChat: (String) -> Void

  /// The safe area's insets, which Start's bottom spacing is measured against.

  /// - Parameters:
  ///   - camera, isAppLocked, isAnyModalVisible, showInviteModal: the Scan code tab's, as
  ///     `QrScanSection` takes them.
  ///   - onBack: the back button and the escape gesture.
  ///   - onOpenChat: opens the chat with the given conversation id, once Start has made it.
  public init(
    viewModel: NewContactViewModel,
    qrScanViewModel: QrScanViewModel,
    qrGenerateViewModel: QrGenerateViewModel,
    camera: any QrCodeCamera,
    isAppLocked: Bool,
    isAnyModalVisible: Bool,
    showInviteModal: @escaping (String, @escaping @MainActor (String) async -> Void) -> Void,
    onInviteSent: @escaping () -> Void,
    onBack: @escaping () -> Void,
    onOpenChat: @escaping (String) -> Void
  ) {
    _viewModel = State(initialValue: viewModel)
    _qrScanViewModel = State(initialValue: qrScanViewModel)
    _qrGenerateViewModel = State(initialValue: qrGenerateViewModel)
    self.camera = camera
    self.isAppLocked = isAppLocked
    self.isAnyModalVisible = isAnyModalVisible
    self.showInviteModal = showInviteModal
    self.onInviteSent = onInviteSent
    self.onBack = onBack
    self.onOpenChat = onOpenChat
  }

  public var body: some View {
    let state = viewModel.state
    ZStack {
      VStack(spacing: 0) {
        header
        if !state.isLoading {
          filterTabs(state)

          Group {
            switch state.currentFilter {
            case .contacts:
              contactsList(state)
            case .scanCode:
              QrScanSection(
                viewModel: qrScanViewModel,
                camera: camera,
                isAppLocked: isAppLocked,
                isAnyModalVisible: isAnyModalVisible,
                showInviteModal: showInviteModal,
                onInviteSent: onInviteSent,
                onEnterCode: enterCode
              )
            case .generateCode:
              QrGenerateSection(viewModel: qrGenerateViewModel, onEnterCode: enterCode)
            }
          }
          // Modifier.weight(1f): the tab's content takes the rest of the screen, from the top.
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
      }

    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .floatingBottomAction(isVisible: state.showsStartButton) {
      GlassButton(
        L10n.string(.contactStartButton),
        size: .large,
        fillsWidth: true
      ) { viewModel.onStartChatClicked() }
    }
    .modalBlur(showCodeEntry)
    // Color(0xFF090C10)
    .background(theme.colors.background.color.ignoresSafeArea())
    .overlay {
      if showCodeEntry {
        CodeEntrySheet(
          state: qrScanViewModel.state.codeEntry, preview: qrScanViewModel.previewCode,
          onSubmit: { qrScanViewModel.onCodeSubmitted($0, note: $1) },
          onDismiss: closeCodeEntry)
      }
    }
    // The request for a typed code went out: say so once and close the sheet
    .onChange(of: qrScanViewModel.state.codeEntry.sent) { _, sent in
      guard sent else { return }
      notifier?.show(.wordCodeSent)
      closeCodeEntry()
    }
    .onChange(of: isAppLocked) { _, locked in
      guard locked else { return }
      showCodeEntry = false
      qrScanViewModel.onAppLocked()
    }
    .toolbar(.hidden, for: .navigationBar)
    .accessibilityAction(.escape, onBack)
    .onAppear { viewModel.onAppear() }
    .task {
      for await event in viewModel.events {
        switch event {
        case .openChat(let conversationId): onOpenChat(conversationId)
        }
      }
    }
  }

  /// Opens the code entry sheet. The scan view model is the sheet's, so it starts here when the Scan
  /// code tab has not.
  private func enterCode() {
    qrScanViewModel.followConnection()
    qrScanViewModel.onErrorDismissed()
    showCodeEntry = true
  }

  private func closeCodeEntry() {
    showCodeEntry = false
    qrScanViewModel.onCodeEntryDismissed()
  }

  /// The back arrow and the title, 52 points tall. Android draws it from the screen's top edge,
  /// under its status bar; here it sits under the status bar, inside the safe area.
  private var header: some View {
    HStack(spacing: .ui(12)) {
      NyxIconButton(size: NyxDimensions.iconSizeMedium, action: onBack) {
        NyxIconView(
          icon: .chevronLeft,
          size: NyxDimensions.iconSizeMedium,
          label: L10n.string(.contentDescBack)
        )
        .foregroundStyle(theme.colors.content)
      }

      Text(L10n.string(.newContactTitle))
        .nyxTextStyle(Self.titleStyle)
        .foregroundStyle(theme.colors.content)
        .lineLimit(1)
        .accessibilityAddTraits(.isHeader)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, .ui(20))
    .padding(.vertical, .ui(10))
    .frame(height: Self.headerHeight)
  }

  /// The tabs, in `ContactFilter`'s order, without Contacts while there are no contacts.
  private func filterTabs(_ state: NewContactUiState) -> some View {
    // Equal thirds, so a long label shrinks inside its own instead of squeezing the last tab.
    EqualWidthRow(spacing: .ui(8), verticalAlignment: .center, slots: ContactFilter.allCases.count)
    {
      ForEach(
        ContactFilter.allCases.filter { $0 != .contacts || state.showsContactsTab }, id: \.self
      ) { filter in
        ContactFilterButton(filter: filter, isSelected: state.currentFilter == filter) {
          viewModel.onFilterSelected($0)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, .ui(20))
    .padding(.vertical, .ui(10))
  }

  /// The contacts, grouped by letter.
  private func contactsList(_ state: NewContactUiState) -> some View {
    ScrollView {
      LazyVStack(spacing: .ui(25)) {
        ForEach(state.contactGroups, id: \.letter) { group in
          HStack(alignment: .top, spacing: .ui(20)) {
            Text(group.letter)
              .nyxTextStyle(Self.letterStyle)
              .foregroundStyle(theme.colors.contentSecondary)
              .frame(width: .ui(20), alignment: .leading)
              .accessibilityAddTraits(.isHeader)

            VStack(spacing: .ui(8)) {
              ForEach(group.contacts, id: \.id) { contact in
                ContactItem(
                  ContactItemModel(
                    id: contact.id, displayName: contact.displayName,
                    picture: contact.picture, isSelected: contact.isSelected)
                ) { viewModel.onContactClicked(contact.id) }
              }
            }
            .frame(maxWidth: .infinity)
          }
        }
      }
      .padding(.ui(20))
    }
  }
}
