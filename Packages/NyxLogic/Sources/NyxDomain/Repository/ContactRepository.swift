import Foundation
/// The contacts of the New Contact screen.
public protocol ContactRepository: Sendable {
  /// Every contact, grouped by the first letter of their name, the groups in alphabetical order.
  func getAllContactsGrouped() async throws -> [ContactGroup]

  /// The contacts whose display name matches `query`.
  func searchContacts(query: String) async throws -> [Contact]

  /// Toggles whether `contactId` is selected, and returns the contact as it is now.
  func toggleContactSelection(contactId: String) async throws -> Contact

  /// The contacts selected now.
  func getSelectedContacts() async throws -> [Contact]

  /// Clears every selection.
  func clearSelections() async throws

  /// Records the person behind a 1:1 conversation, or refreshes the record we already have.
  ///
  /// Called the moment a connection becomes active, from both sides of the pairing. Idempotent:
  /// accepting twice, or re-running the startup backfill, leaves exactly one row per peer.
  ///
  /// - Parameters:
  ///   - conversationId: the direct conversation with this person; doubles as the contact id, so
  ///     opening a contact means opening the chat that already exists.
  ///   - peerDid: the pairwise DID this person is reachable at.
  ///   - displayName: the name we know them by: what the user typed for them, or the name they
  ///     sent with the invitation.
  func upsertDirectContact(conversationId: String, peerDid: String, displayName: String)
    async throws

  /// Derives contacts from the direct conversations already on the device.
  ///
  /// Everyone who paired before contacts were being written has a conversation but no contact
  /// row, so the Contacts tab shows them nothing. Idempotent and safe to call repeatedly.
  func syncContactsFromConversations() async throws

  /// Gives the contact of the direct chat `conversationId` a name of the user's own, or takes it
  /// off again with nil or a blank name. The chat then shows it wherever it shows the contact's
  /// name; the name the contact chose stays on the contact, and nothing is sent to anyone.
  func setNickname(conversationId: String, nickname: String?) async throws

  /// Puts `jpeg`, a picture `AvatarMaker` made, on the contact of the direct chat
  /// `conversationId`, or takes the user's picture off with nil. The chat then shows it in place of
  /// the contact's own, which stays as it is underneath; nothing is sent to anyone.
  func setPicture(conversationId: String, jpeg: Data?) async throws
}
