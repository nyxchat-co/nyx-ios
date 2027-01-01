import Foundation
import NyxDomain
import NyxSecurity
import NyxTestSupport
import os

@testable import NyxData
@testable import NyxPersistence

/// An encrypted database of its own in a temporary folder, closed and removed when the value goes
/// away: where Android's tests use Room in memory or mocked DAOs.
///
/// Every statement any of its connections runs is counted by its SQL (`statements`), so a test
/// can hold a store to the number of reads Android's test verifies on its DAO.
final class TestDatabase: Sendable {
  let database: NyxDatabase
  let statements = StatementLog()
  private let folder: TemporaryFolder

  init() throws {
    let folder = TemporaryFolder("NyxDataTests")
    self.folder = folder
    let statements = statements
    database = try NyxDatabase.open(
      passphraseProvider: Self.passphrase(),
      directory: folder.url,
      statementObserver: { statements.record($0) })
  }

  deinit {
    try? database.close()
  }

  /// The same files opened again, as the next session does after a lock or a process that ended.
  func reopened() throws -> NyxDatabase {
    try NyxDatabase.open(passphraseProvider: Self.passphrase(), directory: folder.url)
  }

  private static func passphrase() -> FakeDatabasePassphraseProvider {
    FakeDatabasePassphraseProvider(
      passphrase: (0..<32).map { UInt8(truncatingIfNeeded: $0 &* 29 &+ 3) })
  }

  var contacts: ContactStore { ContactStore(database: database) }
  var conversations: ConversationStore { ConversationStore(database: database) }
  var groupMembers: GroupMemberStore { GroupMemberStore(database: database) }
  var attachments: AttachmentStore { AttachmentStore(database: database) }
  var hiddenCodes: HiddenCodeStore { HiddenCodeStore(database: database) }
  var account: AccountStore { AccountStore(database: database) }
  var inboxJournal: InboxJournalStore { InboxJournalStore(database: database) }
  var pendingInvitations: PendingInvitationStore { PendingInvitationStore(database: database) }
  var ratchet: RatchetStore { RatchetStore(database: database) }
  var deviceStore: DeviceStore { DeviceStore(database: database) }
  var devices: DeviceDirectory { DeviceDirectory(store: deviceStore) }

  /// Stores the signed list of `root` at `version`, naming `deviceDids` as its linked devices.
  func listDevices(_ root: String, _ deviceDids: [String], version: Int64 = 1) async throws {
    _ = try await deviceStore.apply(
      DeviceListRecord(
        rootDid: root, own: false, version: version, tag: "tag\(version)", blob: Data()),
      devices: deviceDids.map {
        DeviceRecord(rootDid: root, deviceDid: $0, ik: Data(repeating: 1, count: 32))
      }, now: version)
  }

  /// Stores `conversations`.
  func insert(_ conversations: ConversationRecord...) async throws {
    try await self.conversations.insertConversations(conversations)
  }
}

/// How many times each statement ran on a `TestDatabase`, keyed by its SQL as the store wrote it.
final class StatementLog: Sendable {
  private let counts = OSAllocatedUnfairLock(initialState: [String: Int]())

  func record(_ sql: String) {
    counts.withLock { $0[sql, default: 0] += 1 }
  }

  /// How many statements ran so far whose SQL is exactly `sql`.
  func count(_ sql: String) -> Int {
    counts.withLock { $0[sql, default: 0] }
  }
}

/// A participant that joined at `joinedAt`, 0 unless given.
func participant(
  _ did: String, _ name: String, isCurrentUser: Bool, role: ParticipantRole = .member,
  joinedAt: Int64 = 0
) -> Participant {
  Participant(
    userId: did, displayName: name, avatarUrl: nil, role: role, joinedAt: joinedAt,
    isCurrentUser: isCurrentUser)
}

/// The row of a conversation with `participants`, created and updated at `timestamp`.
func conversationRecord(
  id: String,
  type: ConversationType = .direct,
  status: ConversationStatus = .active,
  name: String? = nil,
  participants: [Participant],
  unreadCount: Int = 0,
  timestamp: Int64 = 0,
  isPinned: Bool = false,
  isMuted: Bool = false,
  orgId: String? = nil,
  isHidden: Bool = false,
  markedUnread: Bool = false
) -> ConversationRecord {
  ConversationMapper.toEntity(
    Conversation(
      id: id, name: name, participants: participants, lastMessage: nil, unreadCount: unreadCount,
      isPinned: isPinned, mutedUntil: isMuted ? .max : nil, createdAt: timestamp,
      updatedAt: timestamp, type: type,
      status: status, avatarUrl: nil, orgId: orgId, isHidden: isHidden,
      markedUnread: markedUnread))
}

/// `SecurePreferences` over a `PreferencesKeychain` of their own.
func securePreferences(_ keychain: PreferencesKeychain = PreferencesKeychain()) -> SecurePreferences
{
  SecurePreferences(keychain: keychain)
}

/// A `LocaleManaging` that records each code it is asked to set and throws for the codes it is
/// told to refuse: the Mockito mock of Android's `LocaleManagerInterface`.
final class RecordingLocaleManager: LocaleManaging {
  private struct State: Sendable {
    var codes: [String] = []
    var refused: [String: TestFailure] = [:]
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  /// Every code asked for, oldest first, refused ones included.
  var codes: [String] { state.withLock { $0.codes } }

  /// Makes `setAppLocale(code)` throw `failure`.
  func refuse(_ code: String, with failure: TestFailure) {
    state.withLock { $0.refused[code] = failure }
  }

  func setAppLocale(_ languageCode: String) throws {
    let failure = state.withLock { state in
      state.codes.append(languageCode)
      return state.refused[languageCode]
    }
    if let failure { throw failure }
  }
}
