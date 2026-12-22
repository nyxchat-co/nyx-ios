import NyxDomain
import Testing

@testable import NyxPersistence

/// nyx-android's `ContactMapper`, which has no test there: the DID that only the row holds, and the
/// selection and the avatar, which only the domain model holds.
@Suite
struct ContactMapperTests {
  @Test("a row reads as an unselected contact without an avatar, and writes back with its DID")
  func roundTrip() {
    let row = ContactRecord(id: "contact-1", displayName: "Ana", did: "did:key:zAna")

    let contact = ContactMapper.toDomainModel(row)

    #expect(
      contact == Contact(id: "contact-1", displayName: "Ana", avatarUrl: nil, isSelected: false))
    #expect(ContactMapper.toEntity(contact, did: "did:key:zAna") == row)
  }

  @Test("toDomainModelWithSelection takes the selection; the row never keeps it nor the avatar")
  func selection() {
    let row = ContactRecord(id: "contact-1", displayName: "Ana", did: "did:key:zAna")

    let selected = ContactMapper.toDomainModelWithSelection(row, isSelected: true)

    #expect(selected.isSelected)
    #expect(selected.avatarUrl == nil)
    #expect(!ContactMapper.toDomainModelWithSelection(row, isSelected: false).isSelected)
    let withAvatar = Contact(
      id: "contact-1", displayName: "Ana", avatarUrl: "https://example.org/a.png",
      isSelected: true)
    #expect(ContactMapper.toEntity(withAvatar, did: "did:key:zAna") == row)
  }

  @Test("the list mappings keep the order, and pair each contact with the DID at its position")
  func lists() throws {
    let contacts = [
      Contact(id: "contact-1", displayName: "Ana", avatarUrl: nil),
      Contact(id: "contact-2", displayName: "Bob", avatarUrl: nil),
    ]

    let rows = try ContactMapper.toEntities(contacts, dids: ["did:key:zAna", "did:key:zBob"])

    #expect(
      rows == [
        ContactRecord(id: "contact-1", displayName: "Ana", did: "did:key:zAna"),
        ContactRecord(id: "contact-2", displayName: "Bob", did: "did:key:zBob"),
      ])
    #expect(ContactMapper.toDomainModels(rows) == contacts)
    #expect(try ContactMapper.toEntities([], dids: []) == [])
  }

  @Test("toEntities refuses lists of different sizes, with Kotlin's require message")
  func toEntitiesRefusesMismatchedLists() {
    let contacts = [Contact(id: "contact-1", displayName: "Ana", avatarUrl: nil)]

    #expect(throws: RecordMappingError.contactsAndDidsDiffer) {
      try ContactMapper.toEntities(contacts, dids: [])
    }
    #expect(throws: RecordMappingError.contactsAndDidsDiffer) {
      try ContactMapper.toEntities([], dids: ["did:key:zAna"])
    }
    #expect(
      RecordMappingError.contactsAndDidsDiffer.description
        == "Contacts and DIDs lists must have the same size")
  }
}
