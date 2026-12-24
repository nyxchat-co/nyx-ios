import NyxDomain

/// Converts between `ContactRecord` and the domain's `Contact`: nyx-android's `ContactMapper`
/// (`data/local/database/mapper/ContactMapper.kt`).
///
/// The DID is not in the domain model, so writing a contact takes it apart; avatars are handled
/// apart, and the selection is the UI's, never stored.
public enum ContactMapper {
  /// The contact `entity` holds, unselected and without an avatar, under its nickname when it has
  /// one.
  public static func toDomainModel(_ entity: ContactRecord) -> Contact {
    toDomainModelWithSelection(entity, isSelected: false)
  }

  /// The row of `contact`, reached at `did`.
  public static func toEntity(_ contact: Contact, did: String) -> ContactRecord {
    ContactRecord(id: contact.id, displayName: contact.displayName, did: did)
  }

  /// `toDomainModel(_:)` of each of `entities`, in order.
  public static func toDomainModels(_ entities: [ContactRecord]) -> [Contact] {
    entities.map(toDomainModel)
  }

  /// The row of each of `contacts`, reached at the DID at the same position of `dids`.
  ///
  /// - Throws: `RecordMappingError.contactsAndDidsDiffer` when the two lists differ in size.
  public static func toEntities(_ contacts: [Contact], dids: [String]) throws(RecordMappingError)
    -> [ContactRecord]
  {
    guard contacts.count == dids.count else { throw .contactsAndDidsDiffer }
    return zip(contacts, dids).map { contact, did in toEntity(contact, did: did) }
  }

  /// The contact `entity` holds, selected or not as `isSelected` says, with `picture`, under its
  /// nickname when it has one.
  public static func toDomainModelWithSelection(
    _ entity: ContactRecord, isSelected: Bool, picture: AttachmentImageRef? = nil
  ) -> Contact {
    Contact(
      id: entity.id, displayName: entity.nickname ?? entity.displayName, avatarUrl: nil,
      picture: picture, isSelected: isSelected)
  }
}
