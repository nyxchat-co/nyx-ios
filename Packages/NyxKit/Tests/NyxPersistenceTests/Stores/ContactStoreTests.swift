import GRDB
import NyxTestSupport
import Testing

@testable import NyxPersistence

/// nyx-android's `ContactDaoTest`, one test for each of its tests under its name, on a real
/// SQLCipher database, then the methods it leaves out and the stream.
@Suite(.timeLimit(.minutes(1)))
struct ContactStoreTests {
  private let storage: StoreDatabase
  private let contactDao: ContactStore

  init() throws {
    storage = try StoreDatabase()
    contactDao = storage.contacts
  }

  private func createTestContact(
    id: String = "test_contact",
    displayName: String = "Test Contact",
    did: String = "did:example:test"
  ) -> ContactRecord {
    ContactRecord(id: id, displayName: displayName, did: did)
  }

  @Test("insertContact_insertsContactSuccessfully")
  func insertContactInsertsContactSuccessfully() async throws {
    let contact = createTestContact()

    try await contactDao.insertContact(contact)

    let retrievedContact = try await contactDao.getContactById(contact.id)
    #expect(retrievedContact != nil)
    #expect(retrievedContact?.id == contact.id)
    #expect(retrievedContact?.displayName == contact.displayName)
    #expect(retrievedContact?.did == contact.did)
  }

  @Test("insertContact_replacesExistingContactWithSameId")
  func insertContactReplacesExistingContactWithSameId() async throws {
    let originalContact = createTestContact(displayName: "Original Name")
    var updatedContact = originalContact
    updatedContact.displayName = "Updated Name"
    try await contactDao.insertContact(originalContact)

    try await contactDao.insertContact(updatedContact)

    let retrievedContact = try await contactDao.getContactById(originalContact.id)
    #expect(retrievedContact != nil)
    #expect(retrievedContact?.displayName == "Updated Name")
  }

  @Test("getAllContacts_returnsContactsOrderedByDisplayName")
  func getAllContactsReturnsContactsOrderedByDisplayName() async throws {
    let contactC = createTestContact(
      id: "contact_c", displayName: "Charlie", did: "did:example:charlie")
    let contactA = createTestContact(
      id: "contact_a", displayName: "Alice", did: "did:example:alice")
    let contactB = createTestContact(id: "contact_b", displayName: "Bob", did: "did:example:bob")
    try await contactDao.insertContacts([contactC, contactA, contactB])

    let contacts = try #require(try await first(contactDao.getAllContacts()))

    #expect(contacts.count == 3)
    #expect(contacts.map(\.displayName) == ["Alice", "Bob", "Charlie"])
  }

  @Test("getContactByDid_findsContactByDid")
  func getContactByDidFindsContactByDid() async throws {
    let contact1 = createTestContact(id: "contact1", did: "did:example:123")
    let contact2 = createTestContact(id: "contact2", did: "did:example:456")
    try await contactDao.insertContacts([contact1, contact2])

    let foundContact = try await contactDao.getContactByDid("did:example:456")

    #expect(foundContact != nil)
    #expect(foundContact?.id == "contact2")
    #expect(foundContact?.did == "did:example:456")
  }

  @Test("searchContacts_findsContactsByDisplayName")
  func searchContactsFindsContactsByDisplayName() async throws {
    let contact1 = createTestContact(
      id: "contact1", displayName: "John Smith", did: "did:example:john1")
    let contact2 = createTestContact(
      id: "contact2", displayName: "Jane Doe", did: "did:example:jane")
    let contact3 = createTestContact(
      id: "contact3", displayName: "John Johnson", did: "did:example:john2")
    try await contactDao.insertContacts([contact1, contact2, contact3])

    let searchResults = try await contactDao.searchContacts("John")

    #expect(searchResults.count == 2)
    #expect(searchResults.contains { $0.id == "contact1" })
    #expect(searchResults.contains { $0.id == "contact3" })
    #expect(!searchResults.contains { $0.id == "contact2" })
  }

  @Test("getContactsByIds_returnsContactsWithSpecifiedIds")
  func getContactsByIdsReturnsContactsWithSpecifiedIds() async throws {
    let contact1 = createTestContact(id: "contact1", did: "did:example:contact1")
    let contact2 = createTestContact(id: "contact2", did: "did:example:contact2")
    let contact3 = createTestContact(id: "contact3", did: "did:example:contact3")
    try await contactDao.insertContacts([contact1, contact2, contact3])

    let selectedContacts = try await contactDao.getContactsByIds(["contact1", "contact3"])

    #expect(selectedContacts.count == 2)
    #expect(selectedContacts.contains { $0.id == "contact1" })
    #expect(selectedContacts.contains { $0.id == "contact3" })
    #expect(!selectedContacts.contains { $0.id == "contact2" })
  }

  @Test("getContactsByDids_returnsContactsWithSpecifiedDids")
  func getContactsByDidsReturnsContactsWithSpecifiedDids() async throws {
    let contact1 = createTestContact(id: "contact1", did: "did:example:111")
    let contact2 = createTestContact(id: "contact2", did: "did:example:222")
    let contact3 = createTestContact(id: "contact3", did: "did:example:333")
    try await contactDao.insertContacts([contact1, contact2, contact3])

    let selectedContacts = try await contactDao.getContactsByDids([
      "did:example:111", "did:example:333",
    ])

    #expect(selectedContacts.count == 2)
    #expect(selectedContacts.contains { $0.did == "did:example:111" })
    #expect(selectedContacts.contains { $0.did == "did:example:333" })
    #expect(!selectedContacts.contains { $0.did == "did:example:222" })
  }

  @Test("contactExistsByDid_returnsTrueWhenContactExists")
  func contactExistsByDidReturnsTrueWhenContactExists() async throws {
    let contact = createTestContact(did: "did:example:exists")
    try await contactDao.insertContact(contact)

    #expect(try await contactDao.contactExistsByDid("did:example:exists"))
    #expect(try await !contactDao.contactExistsByDid("did:example:notexists"))
  }

  @Test("getContactCount_returnsCorrectCount")
  func getContactCountReturnsCorrectCount() async throws {
    #expect(try await contactDao.getContactCount() == 0)
    let contacts = [
      createTestContact(id: "contact1", did: "did:example:count1"),
      createTestContact(id: "contact2", did: "did:example:count2"),
      createTestContact(id: "contact3", did: "did:example:count3"),
    ]
    try await contactDao.insertContacts(contacts)

    #expect(try await contactDao.getContactCount() == 3)
  }

  @Test("deleteContactByDid_removesContactWithSpecificDid")
  func deleteContactByDidRemovesContactWithSpecificDid() async throws {
    let contact1 = createTestContact(id: "contact1", did: "did:example:delete")
    let contact2 = createTestContact(id: "contact2", did: "did:example:keep")
    try await contactDao.insertContacts([contact1, contact2])
    #expect(try await contactDao.getContactCount() == 2)

    try await contactDao.deleteContactByDid("did:example:delete")

    #expect(try await contactDao.getContactCount() == 1)
    #expect(try await contactDao.getContactByDid("did:example:delete") == nil)
    #expect(try await contactDao.getContactByDid("did:example:keep") != nil)
  }

  @Test("updateContact_updatesContactInformation")
  func updateContactUpdatesContactInformation() async throws {
    let originalContact = createTestContact(displayName: "Original Name")
    try await contactDao.insertContact(originalContact)

    var updatedContact = originalContact
    updatedContact.displayName = "Updated Name"
    try await contactDao.updateContact(updatedContact)

    let retrievedContact = try await contactDao.getContactById(originalContact.id)
    #expect(retrievedContact != nil)
    #expect(retrievedContact?.displayName == "Updated Name")
  }

  @Test("deleteContact_removesSpecificContact")
  func deleteContactRemovesSpecificContact() async throws {
    let contact1 = createTestContact(id: "contact1", did: "did:example:delete1")
    let contact2 = createTestContact(id: "contact2", did: "did:example:delete2")
    try await contactDao.insertContacts([contact1, contact2])
    #expect(try await contactDao.getContactCount() == 2)

    try await contactDao.deleteContact(contact1)

    #expect(try await contactDao.getContactCount() == 1)
    #expect(try await contactDao.getContactById("contact1") == nil)
    #expect(try await contactDao.getContactById("contact2") != nil)
  }

  @Test("uniqueDidConstraint_preventsInsertionOfDuplicateDids")
  func uniqueDidConstraintPreventsInsertionOfDuplicateDids() async throws {
    let contact1 = createTestContact(id: "contact1", did: "did:example:duplicate")
    let contact2 = createTestContact(id: "contact2", did: "did:example:duplicate")
    try await contactDao.insertContact(contact1)

    try await contactDao.insertContact(contact2)

    let retrievedContact = try await contactDao.getContactByDid("did:example:duplicate")
    #expect(retrievedContact?.id == "contact2")
    #expect(try await contactDao.getContactCount() == 1)
  }

  // MARK: - Beyond ContactDaoTest

  @Test("deleteContactById deletes that contact only")
  func deleteContactByIdDeletesThatContactOnly() async throws {
    try await contactDao.insertContacts([
      createTestContact(id: "contact1", did: "did:example:1"),
      createTestContact(id: "contact2", did: "did:example:2"),
    ])

    try await contactDao.deleteContactById("contact1")

    #expect(try await contactDao.getContactById("contact1") == nil)
    #expect(try await contactDao.getContactById("contact2") != nil)
  }

  @Test("an update or a delete of a contact that is not there changes nothing and does not throw")
  func updateAndDeleteOfMissingContact() async throws {
    try await contactDao.insertContact(createTestContact(id: "contact1", did: "did:example:1"))

    try await contactDao.updateContact(createTestContact(id: "missing", did: "did:example:2"))
    try await contactDao.deleteContact(createTestContact(id: "missing", did: "did:example:2"))

    #expect(try await contactDao.getContactCount() == 1)
    #expect(try await contactDao.getContactById("missing") == nil)
  }

  @Test("the list lookups take an empty list, a match per value, and order by display name")
  func listLookups() async throws {
    try await contactDao.insertContacts([
      createTestContact(id: "contact1", displayName: "Zed", did: "did:example:1"),
      createTestContact(id: "contact2", displayName: "Ann", did: "did:example:2"),
    ])

    #expect(try await contactDao.getContactsByIds([]) == [])
    #expect(try await contactDao.getContactsByDids([]) == [])
    #expect(
      try await contactDao.getContactsByIds(["contact1", "contact2", "contact1"]).map(\.id)
        == ["contact2", "contact1"])
    #expect(
      try await contactDao.getContactsByDids(["did:example:1", "did:example:2"]).map(\.id)
        == ["contact2", "contact1"])
  }

  @Test("searchContacts matches the name by SearchText: case and accents ignored, no wildcards")
  func searchIsPlainText() async throws {
    try await contactDao.insertContacts([
      createTestContact(id: "contact1", displayName: "Ann", did: "did:example:1"),
      createTestContact(id: "contact2", displayName: "Bob", did: "did:example:2"),
    ])

    #expect(try await contactDao.searchContacts("aNN").map(\.id) == ["contact1"])
    #expect(try await contactDao.searchContacts("_").isEmpty)
    #expect(try await contactDao.searchContacts("").count == 2)
  }

  @Test("getAllContacts emits again on every change of the contacts")
  func getAllContactsFollowsChanges() async throws {
    let stream = contactDao.getAllContacts()
    var iterator = stream.makeAsyncIterator()
    #expect(try await iterator.next() == [])

    try await contactDao.insertContact(
      createTestContact(id: "contact1", displayName: "Bob", did: "did:example:1"))
    let afterInsert = try await next(&iterator) { !$0.isEmpty }
    #expect(afterInsert?.map(\.id) == ["contact1"])

    try await contactDao.insertContact(
      createTestContact(id: "contact2", displayName: "Ann", did: "did:example:2"))
    let afterSecond = try await next(&iterator) { $0.count == 2 }
    #expect(afterSecond?.map(\.id) == ["contact2", "contact1"])

    try await contactDao.deleteContactById("contact1")
    let afterDelete = try await next(&iterator) { $0.count == 1 }
    #expect(afterDelete?.map(\.id) == ["contact2"])
  }
}
