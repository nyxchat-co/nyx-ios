import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import os

/// `ContactRepository` over the encrypted database: the port of nyx-android's
/// `data/repository/ContactRepositoryImpl.kt`, with its contact selection held in memory.
///
/// The contacts table is filled two ways: `upsertDirectContact` when a connection becomes active,
/// and a backfill from the direct conversations already on the device, run once per instance the
/// first time anything reads the contacts. A backfill that fails is logged and not run again; one
/// cancelled is run again by the next read.
///
/// Names, ids and DIDs compare, group and sort by their UTF-16 code units, as Kotlin's do
/// (`KotlinText`), save the group letters `getAllContactsGrouped()` merges. Logs carry counts
/// only, never a name, an id or a DID.
public final class ContactRepositoryImpl: ContactRepository {
  /// The grouping bucket of a contact whose name is empty.
  ///
  /// The alphabetical grouping keys off the first character, so an empty name would otherwise
  /// have no group.
  static let ungroupedLetter: UInt16 = 0x23  // "#"

  private struct State: Sendable {
    /// The contact ids selected, in the order they were selected.
    var selectedContactIds: [String] = []
    var backfillDone = false

    func isSelected(_ contactId: String) -> Bool {
      selectedContactIds.contains { KotlinText.equals($0, contactId) }
    }
  }

  private let contactStore: ContactStore
  private let conversationStore: ConversationStore
  private let clock: any NyxClock
  private let log: NyxLog
  private let state = OSAllocatedUnfairLock(initialState: State())
  private let syncRecorder = OSAllocatedUnfairLock<(any SyncRecording)?>(initialState: nil)

  /// Guards the once-per-instance backfill so two readers cannot run it at the same time.
  private let backfillLock = AsyncLock()

  public init(
    contactStore: ContactStore,
    conversationStore: ConversationStore,
    clock: any NyxClock = SystemClock(),
    log: NyxLog = NyxLog(.contacts)
  ) {
    self.contactStore = contactStore
    self.conversationStore = conversationStore
    self.clock = clock
    self.log = log
  }

  /// Every contact, its selection applied, grouped by the uppercase of the first code unit of its
  /// name (`KotlinText.uppercaseChar(_:)`), "#" for an empty name. No two groups have letters
  /// Swift's `==` takes for one, so a letter can key a list section, as Android's does. The groups
  /// are ordered by their smallest code unit, and each group's contacts by name, code unit by
  /// code unit.
  ///
  /// A Swift string cannot hold half a surrogate pair, so every name that starts with one (an
  /// emoji, a mathematical letter) has the letter U+FFFD, and they share one group with the names
  /// that start with U+FFFD itself, where Android gives each half its own group. A letter and a
  /// singleton that decomposes to it, K and the Kelvin sign, are one group too, under the smaller
  /// unit's letter, where Android tells the two apart by their code units.
  ///
  /// - Throws: what the contacts read throws; `CancellationError` when the task is cancelled.
  public func getAllContactsGrouped() async throws -> [ContactGroup] {
    try await ensureBackfilled()

    let contactEntities = try await firstValue(of: contactStore.getAllContacts())

    let pictures = await pictures()
    let selected = state.withLock { $0 }
    let contactsWithSelection = contactEntities.map { entity in
      ContactMapper.toDomainModelWithSelection(
        entity, isSelected: selected.isSelected(entity.id), picture: pictures[entity.id])
    }

    // Keyed by the letter as a Swift string, which merges what `==` merges. Kotlin's groupBy keeps
    // the first-seen order of the keys, which the sort below replaces.
    var groups: [String: [Contact]] = [:]
    var smallestUnits: [String: UInt16] = [:]
    for contact in contactsWithSelection {
      let unit =
        contact.displayName.utf16.first.map(KotlinText.uppercaseChar)
        ?? Self.ungroupedLetter
      let letter = String(decoding: [unit], as: UTF16.self)
      groups[letter, default: []].append(contact)
      smallestUnits[letter] = min(smallestUnits[letter] ?? unit, unit)
    }
    // Each unit falls in one group, so no two groups share a smallest unit. Swift's sort is
    // stable, as Kotlin's sortedBy is.
    return smallestUnits.sorted { $0.value < $1.value }.map { letter, smallestUnit in
      ContactGroup(
        letter: String(decoding: [smallestUnit], as: UTF16.self),
        contacts: (groups[letter] ?? []).sorted {
          KotlinText.precedes($0.displayName, $1.displayName)
        })
    }
  }

  /// The contacts whose name contains `query` by `SearchText`, their selection applied.
  public func searchContacts(query: String) async throws -> [Contact] {
    try await ensureBackfilled()

    let contactEntities = try await contactStore.searchContacts(query)

    let pictures = await pictures()
    let selected = state.withLock { $0 }
    return contactEntities.map { entity in
      ContactMapper.toDomainModelWithSelection(
        entity, isSelected: selected.isSelected(entity.id), picture: pictures[entity.id])
    }
  }

  /// The picture of each contact who set one, by contact id, which is the id of their chat. A read
  /// that fails leaves the pictures out, not the contacts.
  private func pictures() async -> [String: AttachmentImageRef] {
    let contacts = (try? await conversationStore.getKnownContacts()) ?? [:]
    return Dictionary(
      contacts.values.compactMap { contact in
        contact.picture.map { (contact.chatId, $0) }
      }, uniquingKeysWith: { first, _ in first })
  }

  /// Selects `contactId` when it is not selected, else deselects it, and returns the contact.
  ///
  /// - Throws: `ContactNotFoundError` when no contact has `contactId`, Android's
  ///   `IllegalArgumentException`; what the read throws.
  public func toggleContactSelection(contactId: String) async throws -> Contact {
    guard let contactEntity = try await contactStore.getContactById(contactId) else {
      throw ContactNotFoundError(contactId: contactId)
    }

    let isSelected = state.withLock { state in
      if let index = state.selectedContactIds.firstIndex(where: {
        KotlinText.equals($0, contactId)
      }) {
        state.selectedContactIds.remove(at: index)
        return false
      }
      state.selectedContactIds.append(contactId)
      return true
    }

    return ContactMapper.toDomainModelWithSelection(
      contactEntity, isSelected: isSelected, picture: await pictures()[contactId])
  }

  /// The selected contacts that are still stored, ordered by name, each selected.
  public func getSelectedContacts() async throws -> [Contact] {
    let selectedContactIds = state.withLock { $0.selectedContactIds }
    if selectedContactIds.isEmpty {
      return []
    }

    let contactEntities = try await contactStore.getContactsByIds(selectedContactIds)

    let pictures = await pictures()
    return contactEntities.map { entity in
      ContactMapper.toDomainModelWithSelection(
        entity, isSelected: true, picture: pictures[entity.id])
    }
  }

  public func clearSelections() async throws {
    state.withLock { $0.selectedContactIds.removeAll() }
  }

  /// Stores the contact of a direct conversation under `conversationId`, its name trimmed and cut
  /// to `AppConstants.Invite.maxQRNameLength` code units; refuses, with a warning, a blank
  /// conversation id or DID.
  ///
  /// The conversation id doubles as the contact id, so re-accepting or re-running the backfill
  /// overwrites the same row rather than adding a second one. `did` is unique-indexed and the
  /// insert replaces, so a peer that somehow ends up under a new conversation still leaves one
  /// contact behind, not two.
  public func upsertDirectContact(conversationId: String, peerDid: String, displayName: String)
    async throws
  {
    if AndroidText.isBlank(conversationId) || AndroidText.isBlank(peerDid) {
      log.warning("Refusing to store a contact without a conversation and a DID")
      return
    }

    let name = Self.sanitizeName(displayName)
    try await nameUnnamedPeer(conversationId: conversationId, peerDid: peerDid, name: name)
    let nickname = try await contactStore.getContactById(conversationId)?.nickname
    try await contactStore.insertContact(
      ContactRecord(id: conversationId, displayName: name, did: peerDid, nickname: nickname))
  }

  /// A chat made by entering a word code starts with a blank peer: the code names no one, and the
  /// requester types a nickname for itself, not for the owner. The name in the owner's accept is
  /// the first the chat gets, and a profile frame only follows a rename, so it goes into the
  /// chat's participant here, where the header and the list read it.
  private func nameUnnamedPeer(conversationId: String, peerDid: String, name: String) async throws {
    if AndroidText.isBlank(name) { return }
    guard let record = try await conversationStore.getConversationById(conversationId),
      ConversationMapper.toDomainModel(record).participants.contains(where: {
        KotlinText.equals($0.userId, peerDid) && !$0.isCurrentUser
          && AndroidText.isBlank($0.displayName)
      })
    else { return }
    try await MessageControlOps.renameParticipant(
      conversationStore: conversationStore, conversation: record, did: peerDid, name: name)
  }

  /// Stores `nickname`, trimmed and cut to the nickname length, or none for a blank one. Nothing
  /// happens for a chat with no contact.
  public func setNickname(conversationId: String, nickname: String?) async throws {
    try await ensureBackfilled()
    let kept = nickname.map(Self.sanitizeNickname).flatMap { $0.isEmpty ? nil : $0 }
    try await contactStore.setNickname(contactId: conversationId, nickname: kept)
    await syncRecorder.withLock { $0 }?.conversationChanged(conversationId)
  }

  public func setPicture(conversationId: String, jpeg: Data?) async throws {
    // Written and told in one task, which the screen's end does not cancel
    try await Task { [self] in
      try await conversationStore.setContactPicture(
        conversationId: conversationId, jpeg: jpeg, now: clock.currentTimeMillis)
      await syncRecorder.withLock { $0 }?.pictureChanged(conversationId: conversationId)
    }.value
  }

  /// Tells the other devices of the account about a nickname or a picture set here
  /// (`SyncRecording`).
  public func setSyncRecorder(_ recorder: any SyncRecording) {
    syncRecorder.withLock { $0 = recorder }
  }

  /// Stores a contact for each active direct conversation, one per peer DID; stores nothing when
  /// there is none.
  public func syncContactsFromConversations() async throws {
    let nicknames = Dictionary(
      try await contactStore.getContactsWithNickname().map { (CodeUnitKey($0.id), $0.nickname) },
      uniquingKeysWith: { first, _ in first })
    let rows = try await directConversationContacts().map { row in
      var kept = row
      kept.nickname = nicknames[CodeUnitKey(row.id)] ?? nil
      return kept
    }
    if rows.isEmpty { return }

    try await contactStore.insertContacts(rows)
    log.debug("Backfilled \(rows.count) contact(s) from existing conversations")
  }

  /// Fills the contacts table from existing conversations the first time anything reads it.
  ///
  /// On first read rather than at process start: nothing observes contacts until the user opens
  /// the Contacts tab, so paying for this during cold start would buy nothing. A failure here is
  /// logged and swallowed, and the backfill counts as done: a backfill that cannot run must not
  /// take the contact list down with it. A cancellation is thrown and leaves it to the next read.
  private func ensureBackfilled() async throws {
    if state.withLock({ $0.backfillDone }) { return }

    try await backfillLock.withLock {
      if state.withLock({ $0.backfillDone }) { return }
      do {
        try await syncContactsFromConversations()
      } catch let cancellation as CancellationError {
        throw cancellation
      } catch {
        // The type alone: a database error's message quotes its statement
        log.warning(
          "Could not backfill contacts from conversations: \(String(describing: type(of: error)))")
      }
      state.withLock { $0.backfillDone = true }
    }
  }

  /// Contacts derived from the direct conversations that are actually usable.
  ///
  /// ACTIVE as well as DIRECT: a QR scan writes a PENDING conversation the moment the INVITE goes
  /// out, long before the other side has agreed to anything. Filing those as contacts puts people
  /// who never accepted into the Contacts tab, and opening one lands the user in a chat that is
  /// hidden from the chat list and cannot deliver a word.
  ///
  /// The status is checked here rather than left to the query so the rule survives someone
  /// swapping which store method feeds this.
  private func directConversationContacts() async throws -> [ContactRecord] {
    let conversations = try await firstValue(of: conversationStore.getVisibleConversations())

    var seenDids = Set<CodeUnitKey>()
    var contacts: [ContactRecord] = []
    for entity in conversations {
      guard KotlinText.equals(entity.type, ConversationType.direct.rawValue),
        KotlinText.equals(entity.status, ConversationStatus.active.rawValue),
        let peer = ConversationMapper.toDomainModel(entity).participants.first(where: {
          !$0.isCurrentUser
        }),
        !AndroidText.isBlank(peer.userId)
      else { continue }

      // One row per peer: two conversations naming the same DID would collide on the unique
      // index, and the replacing insert would silently keep whichever landed last.
      guard seenDids.insert(CodeUnitKey(peer.userId)).inserted else { continue }
      contacts.append(
        ContactRecord(
          id: entity.id, displayName: Self.sanitizeName(peer.displayName), did: peer.userId))
    }
    return contacts
  }

  /// A nickname the user typed, trimmed and cut to `AppConstants.Validation.maxNicknameLength`
  /// UTF-16 code units.
  static func sanitizeNickname(_ nickname: String) -> String {
    AndroidText.prefix(
      KotlinText.trim(nickname), utf16Units: AppConstants.Validation.maxNicknameLength)
  }

  /// Peer-supplied text on its way into storage: trimmed of Kotlin's whitespace and cut to the
  /// length the QR payload allows, `AppConstants.Invite.maxQRNameLength` UTF-16 code units
  /// (`AndroidText.prefix(_:utf16Units:)`).
  ///
  /// A blank name stays blank. Substituting a placeholder would put a made-up name in the user's
  /// contact list; the grouping buckets empty names under "#" instead.
  static func sanitizeName(_ displayName: String) -> String {
    AndroidText.prefix(
      KotlinText.trim(displayName), utf16Units: AppConstants.Invite.maxQRNameLength)
  }
}

/// No contact has the id a selection asked for: Android's `IllegalArgumentException`, with its
/// message.
public struct ContactNotFoundError: Error, Sendable, Hashable, CustomStringConvertible {
  /// The id asked for.
  public let contactId: String

  public init(contactId: String) {
    self.contactId = contactId
  }

  public var description: String { "Contact not found: \(contactId)" }
}

/// The first value of a store's stream: Kotlin's `Flow.first()`. Cancellation is checked first, as
/// collecting a flow in a cancelled coroutine throws, since a cancelled task's stream ends without
/// a value.
///
/// - Throws: `CancellationError` when the task is cancelled; what the stream ends with;
///   `StreamEndedEmptyError` when it ends without a value.
func firstValue<Element>(of stream: AsyncThrowingStream<Element, any Error>) async throws
  -> Element
{
  try Task.checkCancellation()
  for try await value in stream { return value }
  try Task.checkCancellation()
  throw StreamEndedEmptyError()
}

/// A stream ended without a value where one was awaited: Kotlin's `NoSuchElementException` of
/// `Flow.first()`.
struct StreamEndedEmptyError: Error, Sendable, Hashable, CustomStringConvertible {
  var description: String { "Expected at least one element" }
}
