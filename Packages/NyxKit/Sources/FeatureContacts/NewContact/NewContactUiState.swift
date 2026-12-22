import NyxDomain

/// What the New Contact screen shows: nyx-android's `NewContactUiState`, the contacts grouped by
/// letter, the selection and the tab on screen.
public struct NewContactUiState: Sendable, Hashable {
  public var isLoading: Bool
  public var currentFilter: ContactFilter
  public var contactGroups: [ContactGroup]
  public var selectedContacts: [Contact]
  public var hasSelectedContacts: Bool
  /// The message of the load that failed, or nil.
  public var error: String?

  public init(
    isLoading: Bool = true,
    currentFilter: ContactFilter = .contacts,
    contactGroups: [ContactGroup] = [],
    selectedContacts: [Contact] = [],
    hasSelectedContacts: Bool = false,
    error: String? = nil
  ) {
    self.isLoading = isLoading
    self.currentFilter = currentFilter
    self.contactGroups = contactGroups
    self.selectedContacts = selectedContacts
    self.hasSelectedContacts = hasSelectedContacts
    self.error = error
  }

  /// Whether the Contacts tab shows: there is a contact to pick, or the load failed.
  public var showsContactsTab: Bool {
    !contactGroups.isEmpty || error != nil
  }

  /// Whether the Start button shows: some contact is selected and the Contacts tab is on screen.
  public var showsStartButton: Bool {
    hasSelectedContacts && currentFilter == .contacts
  }
}
