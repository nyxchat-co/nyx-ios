import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `ToggleContactSelectionUseCase`: nyx-android's `ToggleContactSelectionUseCaseTest`.
@Suite(.timeLimit(.minutes(1)))
struct ToggleContactSelectionUseCaseTests {
  private let contactRepository = FakeContactRepository()
  private let useCase: ToggleContactSelectionUseCase

  init() {
    useCase = ToggleContactSelectionUseCase(contactRepository: contactRepository)
  }

  @Test("invoke toggles contact selection successfully")
  func toggles() async throws {
    let contactId = "contact_1"
    let toggledContact = Contact(
      id: contactId, displayName: "Alex Flores", avatarUrl: nil, isSelected: true)
    contactRepository.stub { stubs in
      stubs.toggleContactSelection = { id in
        guard id == contactId else { throw TestFailure("Contact not found: \(id)") }
        return toggledContact
      }
    }

    let result = try await useCase(contactId)

    #expect(result == toggledContact)
    #expect(contactRepository.calls == [.toggleContactSelection(contactId: contactId)])
  }

  @Test("invoke handles invalid contact id")
  func invalidId() async {
    let invalidContactId = "invalid_id"
    contactRepository.stub { stubs in
      stubs.toggleContactSelection = { id in throw TestFailure("Contact not found: \(id)") }
    }

    await #expect(throws: TestFailure("Contact not found: invalid_id")) {
      _ = try await useCase(invalidContactId)
    }
    #expect(contactRepository.calls == [.toggleContactSelection(contactId: invalidContactId)])
  }
}
