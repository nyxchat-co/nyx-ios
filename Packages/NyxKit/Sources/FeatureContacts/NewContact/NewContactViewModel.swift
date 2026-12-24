import NyxDomain
import Observation

/// A one-shot event of the New Contact screen.
public enum NewContactEvent: Sendable, Hashable {
  /// Open the chat `conversationId`: Android's `navigate(Destinations.chatRoute(conversationId))`,
  /// which the composition root carries out.
  case openChat(conversationId: String)
}

/// The New Contact screen's logic.
///
/// It loads the contacts grouped by letter, keeps the tab on screen (Contacts, Scan code, Generate
/// code), toggles a contact's selection, and starts the chat with the selected contact, which it
/// asks the screen to open through `events`. An invite link opened from outside, which waits in the
/// `PendingInviteStore`, switches to the Scan code tab, where it is confirmed.
///
/// Nothing runs as the view model is made: the screen calls `onAppear()`, which loads the
/// contacts and follows the pending invite the first time, where Android does both in `init`.
@MainActor
@Observable
public final class NewContactViewModel: BaseViewModel {
  public private(set) var state = NewContactUiState()

  private let getAllContactsGroupedUseCase: any UseCase<Void, [ContactGroup]>
  private let toggleContactSelectionUseCase: any UseCase<String, Contact>
  private let getSelectedContactsUseCase: any NoParamsUseCase<[Contact]>
  private let startChatWithSelectedContactsUseCase: any NoParamsUseCase<String>
  private let eventSource = ViewModelEvents<NewContactEvent>()

  @ObservationIgnored private var hasAppeared = false

  public init(
    getAllContactsGroupedUseCase: any UseCase<Void, [ContactGroup]>,
    toggleContactSelectionUseCase: any UseCase<String, Contact>,
    getSelectedContactsUseCase: any NoParamsUseCase<[Contact]>,
    startChatWithSelectedContactsUseCase: any NoParamsUseCase<String>,
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.getAllContactsGroupedUseCase = getAllContactsGroupedUseCase
    self.toggleContactSelectionUseCase = toggleContactSelectionUseCase
    self.getSelectedContactsUseCase = getSelectedContactsUseCase
    self.startChatWithSelectedContactsUseCase = startChatWithSelectedContactsUseCase
    super.init(logCategory: .contacts, globalErrorHandler: globalErrorHandler)
  }

  /// The screen's one-shot events, each to every subscriber at the time.
  public var events: AsyncStream<NewContactEvent> { eventSource.stream }

  /// Loads the contacts the first time the screen appears.
  public func onAppear() {
    guard !hasAppeared else { return }
    hasAppeared = true
    loadContacts()
  }

  /// Loads every contact grouped by letter, and the selection.
  private func loadContacts() {
    // Set before the job starts, as Android's first line runs at once on Main.immediate.
    state.isLoading = true
    state.error = nil
    launchWithErrorHandling { [self] in
      do {
        let contactGroups = try await getAllContactsGroupedUseCase(())
        let selectedContacts = try await getSelectedContactsUseCase()

        state.isLoading = false
        state.contactGroups = contactGroups
        state.selectedContacts = selectedContacts
        state.hasSelectedContacts = !selectedContacts.isEmpty
        if !state.showsContactsTab && state.currentFilter == .contacts {
          state.currentFilter = .scanCode
        }
      } catch let cancellation as CancellationError {
        throw cancellation
      } catch {
        state.isLoading = false
        state.error = throwableMessage(error)
        handleError(error, showGlobalBanner: false)
      }
    }
  }

  /// Shows the tab `filter`.
  public func onFilterSelected(_ filter: ContactFilter) {
    state.currentFilter = filter
  }

  /// Toggles the selection of the contact `contactId`, then reads the contacts and the selection
  /// again. A failure shows the banner.
  public func onContactClicked(_ contactId: String) {
    launchWithErrorHandling(showGlobalBanner: true) { [self] in
      do {
        _ = try await toggleContactSelectionUseCase(contactId)

        // Read again, so the rows show the new selection.
        let contactGroups = try await getAllContactsGroupedUseCase(())
        let selectedContacts = try await getSelectedContactsUseCase()

        state.contactGroups = contactGroups
        state.selectedContacts = selectedContacts
        state.hasSelectedContacts = !selectedContacts.isEmpty
      } catch let cancellation as CancellationError {
        throw cancellation
      } catch {
        handleError(error)
      }
    }
  }

  /// Starts the chat with the selected contact and asks the screen to open it. A refusal (no
  /// contact, more than one, no ACTIVE conversation) shows the banner.
  public func onStartChatClicked() {
    launchWithErrorHandling(showGlobalBanner: true) { [self] in
      do {
        let conversationId = try await startChatWithSelectedContactsUseCase()
        eventSource.send(.openChat(conversationId: conversationId))
      } catch let cancellation as CancellationError {
        throw cancellation
      } catch {
        handleError(error)
      }
    }
  }
}
