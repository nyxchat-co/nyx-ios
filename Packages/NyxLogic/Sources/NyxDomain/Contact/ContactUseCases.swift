import Foundation
/// Every contact, grouped alphabetically for the New Contact screen: nyx-android's
/// `GetAllContactsGroupedUseCase`.
public struct GetAllContactsGroupedUseCase: UseCase {
  private let contactRepository: any ContactRepository

  public init(contactRepository: any ContactRepository) {
    self.contactRepository = contactRepository
  }

  public func callAsFunction(_ params: Void = ()) async throws -> [ContactGroup] {
    try await contactRepository.getAllContactsGrouped()
  }
}

/// Every contact currently selected, before a chat starts: nyx-android's
/// `GetSelectedContactsUseCase`.
public struct GetSelectedContactsUseCase: NoParamsUseCase {
  private let contactRepository: any ContactRepository

  public init(contactRepository: any ContactRepository) {
    self.contactRepository = contactRepository
  }

  public func callAsFunction() async throws -> [Contact] {
    try await contactRepository.getSelectedContacts()
  }
}

/// Selects or deselects a contact for starting a new chat: nyx-android's
/// `ToggleContactSelectionUseCase`.
public struct ToggleContactSelectionUseCase: UseCase {
  private let contactRepository: any ContactRepository

  public init(contactRepository: any ContactRepository) {
    self.contactRepository = contactRepository
  }

  /// The contact `params` with its selection toggled.
  public func callAsFunction(_ params: String) async throws -> Contact {
    try await contactRepository.toggleContactSelection(contactId: params)
  }
}

/// Opens the conversation behind the selected contact: nyx-android's
/// `StartChatWithSelectedContactsUseCase`.
///
/// A contact is a projection of an ACTIVE 1:1 conversation: its id *is* that conversation's id
/// (see `ContactRepository.upsertDirectContact`), and the pairwise DIDs the two devices speak over
/// were minted during pairing and live on that conversation. So there is nothing to create here:
/// either the conversation exists, or the devices were never paired and no message addressed to
/// that person could be delivered anyway.
///
/// A multi-select is refused rather than half-built: a real group needs `CreateGroupUseCase`,
/// which mints the group DID, followed by `SendGroupInviteUseCase` per member, the flow the group
/// member picker already implements.
public struct StartChatWithSelectedContactsUseCase: NoParamsUseCase {
  /// Why no chat was opened: Android's `IllegalStateException`s, one case per message.
  public enum Refusal: Error, Sendable, Hashable, CustomStringConvertible {
    case noContactsSelected
    case groupChatsNeedTheGroupFlow
    case noConversationForContact
    case connectionNotActive

    public var description: String {
      switch self {
      case .noContactsSelected: "No contacts selected"
      case .groupChatsNeedTheGroupFlow: "Group chats must be created from the group flow"
      case .noConversationForContact: "No conversation exists for this contact"
      case .connectionNotActive: "This connection is not active yet"
      }
    }
  }

  private let contactRepository: any ContactRepository
  private let messageRepository: any MessageRepository

  public init(contactRepository: any ContactRepository, messageRepository: any MessageRepository) {
    self.contactRepository = contactRepository
    self.messageRepository = messageRepository
  }

  /// The id of the ACTIVE conversation of the one selected contact, with the selection cleared.
  ///
  /// - Throws: A `Refusal` when no contact or more than one is selected, the contact has no
  ///   conversation, or its conversation is not ACTIVE; the selection then stays as it is.
  public func callAsFunction() async throws -> String {
    let selectedContacts = try await contactRepository.getSelectedContacts()

    guard let contact = selectedContacts.first else { throw Refusal.noContactsSelected }

    if selectedContacts.count > 1 {
      throw Refusal.groupChatsNeedTheGroupFlow
    }

    guard let conversation = try await messageRepository.getConversationById(contact.id) else {
      throw Refusal.noConversationForContact
    }

    if conversation.status != .active {
      throw Refusal.connectionNotActive
    }

    try await contactRepository.clearSelections()
    return conversation.id
  }
}

/// Gives a contact a name of the user's own, or takes it off: it shows in the contact's place
/// everywhere on this phone and is never sent.
public struct SetContactNicknameUseCase: Sendable {
  private let contactRepository: any ContactRepository

  public init(contactRepository: any ContactRepository) {
    self.contactRepository = contactRepository
  }

  public func callAsFunction(conversationId: String, nickname: String?) async throws {
    // In a task of its own, so a screen that goes away meanwhile does not cut the write short
    try await Task { [contactRepository] in
      try await contactRepository.setNickname(conversationId: conversationId, nickname: nickname)
    }.value
  }
}

/// Puts a picture of the user's own on a contact, or takes it off: it shows in the place of the
/// contact's picture everywhere on this phone and is never sent.
public struct SetContactPictureUseCase: Sendable {
  private let contactRepository: any ContactRepository

  public init(contactRepository: any ContactRepository) {
    self.contactRepository = contactRepository
  }

  /// - Parameter jpeg: the picture `AvatarMaker` made, or nil to remove the user's.
  public func callAsFunction(conversationId: String, jpeg: Data?) async throws {
    // In a task of its own, so a screen that goes away meanwhile does not cut the write short
    try await Task { [contactRepository] in
      try await contactRepository.setPicture(conversationId: conversationId, jpeg: jpeg)
    }.value
  }
}
