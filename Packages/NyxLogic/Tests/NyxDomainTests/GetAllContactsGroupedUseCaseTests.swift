import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `GetAllContactsGroupedUseCase`: nyx-android's `GetAllContactsGroupedUseCaseTest`.
@Suite(.timeLimit(.minutes(1)))
struct GetAllContactsGroupedUseCaseTests {
  private let contactRepository = FakeContactRepository()
  private let useCase: GetAllContactsGroupedUseCase

  init() {
    useCase = GetAllContactsGroupedUseCase(contactRepository: contactRepository)
  }

  @Test("invoke returns alphabetically grouped contacts")
  func grouped() async throws {
    let expectedGroups = [
      ContactGroup(
        letter: "A",
        contacts: [
          Contact(id: "1", displayName: "Alex Flores", avatarUrl: nil),
          Contact(id: "2", displayName: "Alexander Yankovich", avatarUrl: nil),
        ]),
      ContactGroup(
        letter: "B", contacts: [Contact(id: "3", displayName: "Boris Smith", avatarUrl: nil)]),
    ]
    contactRepository.stub { stubs in stubs.getAllContactsGrouped = { expectedGroups } }

    let result = try await useCase(())

    #expect(result == expectedGroups)
    #expect(contactRepository.calls == [.getAllContactsGrouped])
  }

  @Test("invoke returns empty list when no contacts exist")
  func empty() async throws {
    contactRepository.stub { stubs in stubs.getAllContactsGrouped = { [] } }

    let result = try await useCase(())

    #expect(result.isEmpty)
    #expect(contactRepository.calls == [.getAllContactsGrouped])
  }
}
