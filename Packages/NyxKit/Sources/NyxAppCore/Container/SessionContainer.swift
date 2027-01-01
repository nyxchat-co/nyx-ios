import FeatureBackup
import Foundation
import NyxAttachments
import NyxCall
import NyxData
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPay
import NyxPersistence
import NyxProtocol
import NyxWake

/// The part of the app's object graph that reaches the encrypted database: the database and its
/// stores, and every repository, handler and use case built over them, one instance of each.
///
/// `AppContainer.session()` makes it at its first request. Making it opens nothing: the database
/// is a handle (`NyxDatabase`) that the PIN opens, with the passphrase of the key gate
/// (`KeyGate.Site.databasePassphrase`), and the lock closes, as Android's `SessionOpenHelper`
/// does. The stores and repositories built over the handle outlive the lock; while it is closed
/// each of their queries fails with `NyxDatabaseError.closed`. Its members are built the first
/// time they are asked for, as the app's are.
public final class SessionContainer: Sendable {
  unowned let app: AppContainer
  let singles = Singles()

  let database: NyxDatabase
  let transaction: GRDBTransactionRunner
  let attachmentStore: AttachmentStore
  let contactStore: ContactStore
  let conversationStore: ConversationStore
  let messageStore: MessageStore
  let messageControlOutboxStore: MessageControlOutboxStore
  let inboxJournalStore: InboxJournalStore
  let pendingInvitationStore: PendingInvitationStore
  let whistleFeaturesStore: WhistleFeaturesStore
  let mailboxStore: MailboxStore
  let groupInviteStore: GroupInviteStore
  let groupMemberStore: GroupMemberStore
  let groupRosterOutboxStore: GroupRosterOutboxStore
  let hiddenCodeStore: HiddenCodeStore
  let accountStore: AccountStore
  let ratchetStore: RatchetStore
  let deviceStore: DeviceStore
  let diagEventStore: DiagEventStore
  let callStore: GRDBCallStore
  let groupCallStore: GRDBGroupCallStore
  let groupRingKeyStore: GroupRingKeyStore

  /// Makes the database handle over the passphrase of `app`'s key gate, closed, and builds its
  /// stores.
  init(app: AppContainer) {
    self.app = app
    let database = NyxDatabase(passphraseProvider: app.keyGate)
    self.database = database
    transaction = GRDBTransactionRunner(database: database)
    attachmentStore = AttachmentStore(database: database)
    contactStore = ContactStore(database: database)
    conversationStore = ConversationStore(database: database)
    messageStore = MessageStore(database: database)
    messageControlOutboxStore = MessageControlOutboxStore(database: database)
    inboxJournalStore = InboxJournalStore(database: database)
    pendingInvitationStore = PendingInvitationStore(database: database)
    whistleFeaturesStore = WhistleFeaturesStore(database: database)
    mailboxStore = MailboxStore(database: database)
    groupInviteStore = GroupInviteStore(database: database)
    groupMemberStore = GroupMemberStore(database: database)
    groupRosterOutboxStore = GroupRosterOutboxStore(database: database)
    hiddenCodeStore = HiddenCodeStore(database: database)
    accountStore = AccountStore(database: database)
    ratchetStore = RatchetStore(database: database)
    deviceStore = DeviceStore(database: database)
    diagEventStore = DiagEventStore(database: database)
    callStore = GRDBCallStore(database: database)
    groupCallStore = GRDBGroupCallStore(database: database)
    groupRingKeyStore = GroupRingKeyStore(database: database)
  }

  func single<Value: Sendable>(_ key: String = #function, _ make: () throws -> Value) rethrows
    -> Value
  {
    // What is built once may start work that lasts: none of it takes on the reach of whatever
    // happened to ask for it first (`MailboxReach`)
    try MailboxReach.$current.withValue(nil) { try singles.value(key, make) }
  }

  // MARK: - Repositories

  var inboxJournalRecorder: InboxJournalRecorder {
    single {
      InboxJournalRecorder(
        store: inboxJournalStore, maxAttempts: AppConstants.WebSocket.inboxMaxHandlerAttempts)
    }
  }
  var deviceDirectory: DeviceDirectory {
    single { DeviceDirectory(store: deviceStore) }
  }
  var linkedPairSecrets: LinkedPairSecrets {
    LinkedPairSecrets(directory: deviceDirectory, conversations: conversationStore)
  }
  var ratchetPeerDirectory: StoreRatchetPeerDirectory {
    single {
      StoreRatchetPeerDirectory(
        conversationStore: conversationStore, groupMemberStore: groupMemberStore,
        groupInviteStore: groupInviteStore,
        messageStore: messageStore, contactStore: contactStore, deviceStore: deviceStore,
        history: app.restoredHistory, devices: deviceDirectory, groupCatchUp: groupCatchUp)
    }
  }
  var groupCatchUp: GroupCatchUp {
    single {
      GroupCatchUp(
        members: groupMemberStore, rosterOutbox: groupRosterOutboxStore,
        removeOutbox: GroupRemoveOutboxStore(database: database),
        leaveOutbox: GroupLeaveOutboxStore(database: database), messages: messageStore,
        preferences: app.autoDownloadPreferences, history: app.restoredHistory,
        clock: app.systemClock)
    }
  }
  /// The pairwise Olm sessions, over the app's pickle-key provider and the journal's transaction.
  var ratchetService: RatchetService {
    single {
      let service = RatchetService(
        store: ratchetStore, journal: inboxJournalRecorder, transaction: transaction,
        cryptoProvider: app.ratchetCryptoProvider, directory: ratchetPeerDirectory,
        deviceStore: deviceStore, deviceIntake: deviceListIntake,
        initSender: { [unowned self] in ratchetInitSender })
      service.setSpareUsedHandler { [unowned self] ours, peer in
        try? await spareParker.park(ourDid: ours, peerDid: peer)
      }
      return service
    }
  }
  /// Takes a peer root's signed device list in, from a `devices` frame or in band.
  var deviceListIntake: DeviceListIntake {
    single {
      DeviceListIntake(
        store: deviceStore, ratchet: ratchetStore, peers: ratchetPeerDirectory,
        verify: { [naviaManager = app.naviaManager] blob, root in
          try await naviaManager.verifyDeviceListIfOpen(blob: blob, expectedRoot: root)
        }, clock: app.systemClock,
        onApplied: { [unowned self] in await ringTokenSync.give(flush: false) })
    }
  }
  var spareParker: SpareParker {
    single {
      SpareParker(
        store: deviceStore, ratchet: { [unowned self] in ratchetService },
        outbox: { [unowned self] in controlOutboxRepository }, clock: app.systemClock)
    }
  }
  var deviceFramesRepository: DeviceFramesRepositoryImpl {
    single {
      DeviceFramesRepositoryImpl(
        intake: deviceListIntake, store: deviceStore, peers: ratchetPeerDirectory,
        ratchet: { [unowned self] in ratchetService }, clock: app.systemClock)
    }
  }
  var ratchetInitSender: RatchetInitSender {
    single {
      RatchetInitSender(
        service: { [unowned self] in ratchetService }, navia: app.naviaManager,
        webSocket: app.webSocketRepository, whistleWire: app.accountLinks,
        firstWriteHeld: { [unowned self] did in await firstWriteWait.holds(did) })
    }
  }
  var ratchetSessions: RatchetSessionsImpl {
    single {
      RatchetSessionsImpl(
        service: { [unowned self] in ratchetService },
        messages: { [unowned self] in messageRepository }, directory: ratchetPeerDirectory,
        initSender: { [unowned self] in ratchetInitSender },
        control: { [unowned self] in controlOutboxRepository },
        parkSpare: { [unowned self] ours, peer in
          try? await spareParker.parkIfNone(ourDid: ours, peerDid: peer)
        }, isMain: { [unowned self] in (try? await deviceDirectory.isMain()) ?? false },
        isolated: syncRoutes,
        movedBack: { [unowned self] ours in
          // The contact's `call_auth` is derived from both DIDs
          app.mediatorAuthAdvertiser.advertiseLater(ours)
        }, backupOutdated: { [unowned self] in app.markBackupOutdated() },
        forgetMarks: { [unowned self] did in
          try? await PayStore(database: database).forgetFunded(did: did)
        },
        clock: app.systemClock,
        ownRootNaming: { [unowned self] did in try? await deviceDirectory.rootNaming(did) },
        firstWriteHeld: { [unowned self] did in await firstWriteWait.holds(did) },
        firstWriteAsked: { [unowned self] did in await firstWriteWait.asked(did) },
        introductions: { [unowned self] in introductions })
    }
  }
  var receiveDidAttributesReader: ReceiveDidAttributesReader {
    single {
      ReceiveDidAttributesReader(
        conversationStore: conversationStore, groupMemberStore: groupMemberStore,
        callStore: callStore, deviceStore: deviceStore, mailboxStore: mailboxStore,
        ringKeys: groupRingKeyStore,
        mayCall: { [unowned self] in await linkedCallRule.allows($0) })
    }
  }
  var contactRepository: ContactRepositoryImpl {
    single {
      let repository = ContactRepositoryImpl(
        contactStore: contactStore, conversationStore: conversationStore)
      repository.setSyncRecorder(syncOutbox)
      return repository
    }
  }
  /// Which chats are verified, how, and the handshakes that verify them.
  var contactVerificationRepository: ContactVerificationRepositoryImpl {
    single {
      ContactVerificationRepositoryImpl(
        conversationStore: conversationStore, contactStore: contactStore,
        outboxStore: messageControlOutboxStore, transaction: transaction,
        advertiser: app.mediatorAuthAdvertiser, naviaManager: app.naviaManager,
        folding: messageRepository,
        shownCodes: { [unowned self] in await inviteRepository.shownCodes() },
        parkMerge: { [unowned self] ours, peer, old in
          await inviteRepository.parkMerge(ourDid: ours, peerDid: peer, oldChatId: old)
        },
        sessionCount: { [ratchetStore] ours, peer in
          try await ratchetStore.sessionCount(ourDid: ours, peerDid: peer)
        })
    }
  }
  /// The secret code of the hidden chats, tagged under the data keys of the key vault.
  var hiddenCodeRepository: HiddenCodeRepositoryImpl {
    single {
      HiddenCodeRepositoryImpl(
        hiddenCodeStore: hiddenCodeStore, conversationStore: conversationStore,
        tagger: app.keyVault, transaction: transaction)
    }
  }
  var recentContactsRepository: RecentContactsRepositoryImpl {
    single {
      RecentContactsRepositoryImpl(
        conversationStore: conversationStore, groupMemberStore: groupMemberStore)
    }
  }
  var groupRepository: GroupRepositoryImpl {
    single {
      let repository = GroupRepositoryImpl(
        database: database, naviaManager: app.naviaManager, naviaRepository: app.naviaRepository,
        webSocketRepository: app.webSocketRepository, userRepository: app.userRepository,
        mediatorAuthAdvertiser: app.mediatorAuthAdvertiser,
        mediatorDID: app.mediatorDID, mediatorOrigin: app.mediatorOrigin,
        controlOutbox: { [unowned self] in controlOutboxRepository }, isolated: syncRoutes,
        receiveDids: receiveDidFactory, mailboxWire: app.accountLinks, payFunding: pay.funder,
        mailboxCloser: mailboxCloser,
        groupMoves: { [unowned self] in mailboxMigrator }, devices: deviceDirectory,
        newChat: newContactHooks, catchUps: groupCatchUp, rosterLock: rosterLock)
      repository.setSyncRecorder(syncOutbox)
      return repository
    }
  }
  /// The lock that serialises roster, leave and remove work: the group repository, the group moves
  /// and the rebinds of group members take turns on it.
  var rosterLock: AsyncLock { single { AsyncLock() } }
  /// The send path's attachments, which the message repository hands its items to.
  var outgoingAttachments: RoomOutgoingAttachments {
    single {
      RoomOutgoingAttachments(
        attachmentStore: attachmentStore, sources: app.attachmentSources,
        files: app.attachmentFileStore, transfers: { [unowned app] in app.transferManager })
    }
  }
  var conversationMediaRepository: ConversationMediaRepositoryImpl {
    single { ConversationMediaRepositoryImpl(attachmentStore: attachmentStore) }
  }
  var scheduledMessageRepository: any ScheduledMessageRepository { messageRepository }
  var messageRepository: MessageRepositoryImpl {
    single {
      let repository = MessageRepositoryImpl(
        messageStore: messageStore, conversationStore: conversationStore,
        groupMemberStore: groupMemberStore, groupInviteStore: groupInviteStore,
        groupRosterOutboxStore: groupRosterOutboxStore,
        chatDeleteOutboxStore: ChatDeleteOutboxStore(database: database),
        contactStore: contactStore, callStore: callStore,
        naviaManager: app.naviaManager,
        webSocketRepository: app.webSocketRepository, groupRepository: groupRepository,
        transaction: transaction,
        mediatorAuthAdvertiser: app.mediatorAuthAdvertiser, whistleWire: app.accountLinks,
        outgoingAttachments: outgoingAttachments, payFunding: pay.funder,
        mailboxCloser: mailboxCloser, paymentNotices: app.paymentNotices,
        followers: { [unowned self] in peerFrameFollowers }, devices: deviceDirectory,
        inFlight: sendsInFlight)
      repository.setSyncRecorder(syncOutbox)
      repository.setIntroductions { [unowned self] in introductions }
      repository.setHistoryOwed { [unowned self] in try await owesHistory() }
      return repository
    }
  }

  /// What follows each frame the user writes to a peer: the receipts owed to it, and what is owed
  /// to the other devices of the account.
  var peerFrameFollowers: PeerFrameFollowers {
    single {
      PeerFrameFollowers([app.deliveredReceipts, controlOutboxRepository, syncOutbox])
    }
  }

  // MARK: - Sync between the devices of the account

  var syncStore: SyncStore { single { SyncStore(database: database) } }
  /// What the person's actions queue for the other devices, and what sends it.
  var syncOutbox: SyncOutbox {
    single {
      SyncOutbox(
        store: syncStore, devices: deviceStore, conversations: conversationStore,
        contacts: contactStore, wire: controlWire, draw: SyncOutbox.systemDraw,
        routes: syncRoutes, clock: app.systemClock,
        spread: { [links = app.mailboxLinks] pairs in links.spread(pairs) }
      )
      .sendingCallWords(app.callWordGate)
    }
  }
  var syncRoutes: MailboxSyncRoutes {
    single {
      MailboxSyncRoutes(
        anonymity: app.maximumAnonymity, store: deviceStore, roots: ownRoots,
        wire: app.accountLinks, whistles: app.whistleLinks)
    }
  }
  /// Told the chats of one act on several before it writes any (`MailboxLinks.spread`).
  var spreadChats: @Sendable ([String]) async -> Void {
    { [routes = syncRoutes, links = app.mailboxLinks] conversationIds in
      var mailboxes: [String] = []
      // A chat with no DID of its own, or one the store cannot tell of, is the main account's
      var main = false
      for id in conversationIds {
        if let did = try? await routes.isolatedDid(ofConversation: id) {
          mailboxes.append(did)
        } else {
          main = true
        }
      }
      links.spread(mailboxes, besideMain: main)
    }
  }
  var staleListRelay: StaleListRelay {
    single {
      StaleListRelay(
        devices: deviceStore, conversations: conversationStore, groupMembers: groupMemberStore,
        outbox: syncOutbox,
        oweList: { [unowned self] conversationId, recipient, list in
          try await controlOutboxRepository.oweDevicesUnlessQueued(
            conversationId: conversationId, recipient: recipient, body: list)
        },
        release: { [unowned self] conversationId, recipient in
          await releaseDeviceList(conversationId: conversationId, recipient: recipient)
        }, clock: app.systemClock)
    }
  }
  var syncApplier: SyncApplier {
    single {
      SyncApplier(
        store: syncStore, devices: deviceStore, conversations: conversationStore,
        messages: messageStore, contacts: contactStore, groupMembers: groupMemberStore,
        transaction: transaction, control: messageControlRepository,
        deletion: messageDeletionRepository,
        effects: SyncEffects(
          readvertise: { [unowned self] in try await messageRepository.readvertiseOurDidIn($0) },
          inbound: { [unowned self] document in
            try await incomingChatMessageHandler.handleMessage(document)
            try await incomingAttachmentMessageHandler.handleMessage(document)
            try await incomingGroupMessageHandler.handleMessage(document)
            try await incomingControlFrameHandler.handleMessage(document)
          },
          applySettings: { [unowned self] name, level in
            if let name {
              try await syncOutbox.takeName(name, in: transaction) {
                try await controlOutboxRepository.takeDisplayName(name, rev: nil)
              }
            }
            guard let level else { return }
            switch await app.setPrivacyLevel.takeOver(level) {
            case .applied: break
            // Unacknowledged, so the frame comes again: one not stored is taken again after a kill
            case .notSaved, .notChanged, .failed, .belowMain: throw PrivacyLevelNotTakenError()
            }
          },
          tellLevel: { [unowned app] in await app.setPrivacyLevel.tellInForce() },
          mainLevelMoved: { [unowned self] in
            // Apart from the frame, which does not wait for a pass over every DID
            Task { [readvertise = readvertiseReceiveDidsUseCase] in _ = try? await readvertise() }
          },
          linking: { [unowned self] item, device in try await linkSyncItems.take(item, from: device)
          },
          deleteChat: { [unowned self] conversationId in
            let leftovers = try await messageDeletionRepository.leftoversOf(
              conversationId: conversationId)
            try await messageRepository.deleteConversation(conversationId)
            Task { [messageDeletionRepository] in
              await messageDeletionRepository.clearLeftovers(
                conversationId: conversationId, leftovers: leftovers, withdrawNotifications: true)
            }
          },
          leaveGroup: { [unowned self] groupId, erase, heard in
            try await groupRepository.leaveGroup(
              groupId: groupId, eraseMine: erase, heard: heard, successor: nil
            )
            .retryUnlessRefused()
          },
          removeMember: { [unowned self] groupId, memberDid, heard in
            try await groupRepository.removeMember(
              groupId: groupId, memberGroupDid: memberDid, heard: heard
            ).retryUnlessRefused()
          },
          members: { [unowned self] in
            try await incomingGroupMessageHandler.handleOwnMembers($0)
          },
          storeAttachment: {
            [unowned self] conversationId, ourDid, wireId, body, bytes, at, sentAt in
            guard let conversation = try await messageRepository.getConversationById(conversationId)
            else { return }
            let localId = WireLimits.newID()
            let stored = try await incomingAttachmentRepository.storeSentDescriptor(
              conversation: conversation, messageId: localId, wireId: wireId, ourDid: ourDid,
              body: body, bodyBytes: bytes, at: at, sentAt: sentAt)
            if stored == .stored { app.transferManager.onDescriptorStored(messageId: localId) }
          },
          readElsewhere: { [unowned self] in await app.clearReadChatNotice() },
          noteToSelf: { [unowned self] in try await messageRepository.getOrCreateNoteToSelf().id },
          quietNotice: { [unowned app] in app.incomingNotifier.notifyQuietly($0) },
          callHandled: { [unowned app] conversationId, word in
            await app.callHandledElsewhere(word, conversationId: conversationId)
          },
          passOnCallWord: { [unowned self] inner, conversationId, ourDid, deviceId in
            await syncOutbox.passOnCallWord(
              inner, conversationId: conversationId, ourDid: ourDid, except: deviceId)
          },
          passOn: { [unowned self] item, deviceId in
            try await syncOutbox.passOn(item, from: deviceId)
          },
          takeName: { [unowned self] name, rev in
            try await syncOutbox.takeName(name, in: transaction) {
              try await controlOutboxRepository.takeDisplayName(name, rev: rev)
            }
          },
          makeAvatar: { AvatarMaker().avatar(of: $0) },
          takeAvatar: { [unowned self] jpeg, rev in
            try await controlOutboxRepository.takeAvatar(jpeg, rev: rev)
          },
          retellPicture: { [unowned self] conversationId in
            await syncOutbox.retellPicture(conversationId: conversationId)
          },
          groupCallStarted: { [unowned self] start, ourDid, conversationId, at in
            guard let conversation = try await messageRepository.getConversationById(conversationId)
            else { return }
            _ = try await groupCallRepository.applyStart(
              start, from: ourDid, conversation: conversation, receivedAt: at)
          },
          heardRingKeeper: { [unowned self] in await ringTokenSync.giveAgain(deviceId: $0) }),
        relay: staleListRelay, routes: syncRoutes, clock: app.systemClock)
    }
  }

  /// The wallet of payment tokens and the engine that stocks it.
  var pay: PayModule {
    single {
      PayModule(
        store: PayStore(database: database), preferences: app.autoDownloadPreferences,
        controlClient: app.mediatorControlClient, tor: app.torController, torHttp: app.torHttp,
        onionHosts: app.platform.onionHosts, pinnedSession: app.pinnedSession,
        gate: app.clearnetGate, origin: app.mediatorOrigin,
        issuerURL: app.platform.payIssuerURL, bridges: app.torBridgeStore.current,
        mailboxRouting: PayMailboxRouting(
          socket: { [unowned self] in
            (try? await mailboxRepository.socket(ofMarkOn: $0)) ?? .unknown
          },
          control: app.mailboxLinks, isUp: { [unowned self] in app.mailboxLinks.isUp($0) }),
        // Not over `self`: the catch-up of the marks may sleep past the end of this session
        mailboxRenewal: PayMailboxRenewal(
          isUp: { [unowned app] in app.mailboxLinks.isUp($0) },
          dueAt: { [mailboxStore] in try await mailboxStore.renewDueAt(did: $0) },
          setDue: { [mailboxStore] in _ = try await mailboxStore.setRenewDue(did: $0, at: $1) }),
        mailboxSession: { [unowned app] in app.mailboxLinks.anyMediatorSession() },
        devices: OwnPayDevices(
          directory: deviceDirectory, store: deviceStore, outbox: { [unowned self] in syncOutbox }),
        tokensTaken: { [unowned self] in await messageRepository.resendParked() },
        markInvites: { [unowned self] in inviteRepository.markInvites() },
        chats: PayActiveChats(
          conversations: conversationStore, messages: messageStore, members: groupMemberStore,
          devices: deviceStore))
    }
  }
  var whistleAttachmentsRepository: WhistleAttachmentsRepositoryImpl {
    single {
      WhistleAttachmentsRepositoryImpl(
        whistleFeaturesStore: whistleFeaturesStore, attachmentStore: attachmentStore,
        conversationStore: conversationStore)
    }
  }
  var whistleRepository: WhistleRepositoryImpl {
    single {
      WhistleRepositoryImpl(
        orgDirectoryRepository: app.orgDirectoryRepository, naviaRepository: app.naviaRepository,
        whistleWire: app.accountLinks, messageRepository: messageRepository,
        conversationStore: conversationStore, messageStore: messageStore,
        groupMemberStore: groupMemberStore, userRepository: app.userRepository,
        whistleAttachments: whistleAttachmentsRepository, transaction: transaction,
        mediatorDidRepository: app.mediatorDidRepository, mediatorDID: app.mediatorDID,
        mediatorOrigin: app.mediatorOrigin)
    }
  }
  /// The `prekey/1` directory a chat or a link pair publishes and fetches its keys with.
  var inviteKeyDirectory: RoutedInviteKeys {
    single {
      RoutedInviteKeys(
        main: MediatorInviteKeys(controlClient: app.mediatorControlClient),
        channel: app.mailboxLinks,
        // A DID that cannot be told is kept off the main socket
        isMailbox: { [naviaManager = app.naviaManager] in
          (try? await naviaManager.isMailboxDid($0)) ?? true
        },
        anonymityOn: { [anonymity = app.maximumAnonymity] in anonymity.isOn })
    }
  }
  var inviteRepository: InviteRepositoryImpl {
    single {
      InviteRepositoryImpl(
        webSocketRepository: app.webSocketRepository, naviaRepository: app.naviaRepository,
        naviaManager: app.naviaManager, mediatorAuthAdvertiser: app.mediatorAuthAdvertiser,
        accountStore: accountStore, messageRepository: messageRepository,
        userRepository: app.userRepository, contactRepository: contactRepository,
        contactVerification: contactVerificationRepository,
        keyDirectory: inviteKeyDirectory,
        slotDirectory: MediatorInviteSlots(
          controlClient: app.mediatorControlClient, channel: app.mailboxLinks,
          isMailbox: { [naviaManager = app.naviaManager] in
            (try? await naviaManager.isMailboxDid($0)) ?? true
          },
          anonymityOn: { [anonymity = app.maximumAnonymity] in anonymity.isOn }),
        slotCodec: InviteSlotCodec(argon2: app.argon2Kdf),
        wordCode: WordCode(words: Bip39Wordlist.english),
        pendingInvitationStore: pendingInvitationStore,
        mediatorDID: app.mediatorDID, mediatorOrigin: app.mediatorOrigin,
        mailboxes: mailboxFlows, mailboxCloser: mailboxCloser,
        onFirstCommit: { [unowned self] conversationId in
          Task { await applyDefaultChatTimerUseCase(conversationId: conversationId) }
        },
        newContactRings: newContactHooks, payFunding: pay.funder,
        bringUpMainSocket: { [unowned self] in
          if await mainSocketWantedUseCase() { return }
          try? await app.webSocketRepository.connect()
          _ = try? await app.webSocketRepository.awaitConnected(
            timeoutMs: AppConstants.Mailbox.bringUpTimeout.wholeMilliseconds)
        })
    }
  }
  var mediatorRoutingRepository: MediatorRoutingRepositoryImpl {
    single {
      MediatorRoutingRepositoryImpl(
        conversationStore: conversationStore, groupMemberStore: groupMemberStore,
        endedMemberships: EndedGroupMembershipStore(database: database),
        deviceStore: deviceStore, mediatorAuthAdvertiser: app.mediatorAuthAdvertiser)
    }
  }
  var incomingAttachmentRepository: IncomingAttachmentRepositoryImpl {
    single {
      IncomingAttachmentRepositoryImpl(
        messageStore: messageStore, conversationStore: conversationStore,
        attachmentStore: attachmentStore, transaction: transaction,
        blobDeletes: { [unowned app] in app.whistleBlobDeletes })
    }
  }
  var outgoingAttachmentRepository: OutgoingAttachmentRepositoryImpl {
    single {
      OutgoingAttachmentRepositoryImpl(
        messageStore: messageStore, conversationStore: conversationStore,
        attachmentStore: attachmentStore, transaction: transaction, sources: app.attachmentSources)
    }
  }

  // MARK: - Transfers

  var transferStore: TransferStore {
    single {
      TransferStore(
        attachmentStore: attachmentStore, messageStore: messageStore,
        mailboxStore: mailboxStore, deviceStore: deviceStore, transaction: transaction,
        atMaximum: { [unowned app] in app.mediatorRouteRepository.privacyLevel == .maximum })
    }
  }
  var downloadStore: DownloadStore {
    single {
      DownloadStore(
        attachmentStore: attachmentStore, messageStore: messageStore,
        conversationStore: conversationStore, mailboxStore: mailboxStore, transaction: transaction,
        waitsForOwnDid: { [unowned self] in
          try await transferStore.waitsForOwnDid(conversation: $0)
        })
    }
  }
  var itemPreparer: ItemPreparer {
    single {
      ItemPreparer(
        store: transferStore, sources: app.attachmentSources, files: app.attachmentFileStore,
        transcoder: app.videoTranscoder, session: app.appLockObserver,
        mediaQuality: app.mediaQualityRepository,
        maximum: { [anonymity = app.maximumAnonymity] in anonymity.isOn })
    }
  }
  var itemUploader: ItemUploader {
    single {
      ItemUploader(
        store: transferStore, grants: app.blobControl, uploads: app.routedBlobTransfers,
        files: app.attachmentFileStore, session: app.appLockObserver,
        whistles: whistleAttachmentsRepository, whistleLanes: app.whistleBlobLanes)
    }
  }
  var itemDownloader: ItemDownloader {
    single {
      ItemDownloader(
        store: downloadStore, grants: app.blobControl, downloads: app.routedBlobTransfers,
        files: app.attachmentFileStore, session: app.appLockObserver,
        whistleLanes: app.whistleBlobLanes)
    }
  }

  // MARK: - Storage

  /// What the phone holds of each chat, and what the user can take off it.
  var storageRepository: StorageRepositoryImpl {
    single {
      StorageRepositoryImpl(
        attachmentStore: attachmentStore, messageStore: messageStore,
        conversationStore: conversationStore, files: app.attachmentFileStore,
        footprint: .app(), transaction: transaction,
        outgoing: { [unowned self] in outgoingAttachments }, clock: app.systemClock,
        navia: { [unowned app] in app.naviaManager },
        compact: { [database] in
          do {
            try await database.compact()
          } catch {
            NyxLog(.persistence).debug("Compacting the database failed: \(errorTypeName(error))")
          }
        })
    }
  }

  // MARK: - The socket's handlers and sweeps

  var deferredReceipts: DeferredReceipts { single { DeferredReceipts() } }
  var incomingInvitationHandler: IncomingInvitationHandler {
    single {
      IncomingInvitationHandler(
        processIncomingInvitationUseCase: ProcessIncomingInvitationUseCase(
          inviteRepository: inviteRepository),
        processInviteAcceptUseCase: ProcessInviteAcceptUseCase(
          messageRepository: messageRepository, contactRepository: contactRepository,
          contactVerification: contactVerificationRepository,
          defaultTimer: applyDefaultChatTimerUseCase, owePeerProfile: owePeerProfileUseCase,
          newContactRings: newContactHooks),
        inviteRepository: inviteRepository, invitationPrompter: app.invitationPrompter,
        incomingNotifier: app.incomingNotifier, flushControlOutbox: flushControlOutboxUseCase)
    }
  }
  var incomingChatMessageHandler: IncomingChatMessageHandler {
    single {
      IncomingChatMessageHandler(
        messageRepository: messageRepository, groupRepository: groupRepository,
        incomingNotifier: app.incomingNotifier, receipts: app.deliveredReceipts,
        pendingFrames: pendingGroupFrames,
        resendParked: { [unowned self] in await messageRepository.resendParked() })
    }
  }
  var incomingGroupMessageHandler: IncomingGroupMessageHandler {
    single {
      IncomingGroupMessageHandler(
        groupRepository: groupRepository, pendingFrames: pendingGroupFrames,
        messageDeletion: messageDeletionRepository,
        retryParked: { [unowned self] in _ = try? await retryPendingGroupFramesUseCase() },
        flushGroupQueue: { [unowned self] in
          await messageRepository.flushGroupQueue(groupId: $0)
        })
    }
  }
  var pendingGroupFrames: PendingGroupFrames {
    single {
      PendingGroupFrames(
        database: database, messageRepository: messageRepository,
        chatHandler: { [unowned self] in incomingChatMessageHandler },
        attachmentHandler: { [unowned self] in incomingAttachmentMessageHandler },
        controlHandler: { [unowned self] in incomingControlFrameHandler },
        relayStale: { [unowned self] frame in
          try await staleListRelay.check(messageJson: frame, newCall: false)
        })
    }
  }
  var incomingDeliveredReceiptHandler: IncomingDeliveredReceiptHandler {
    single {
      IncomingDeliveredReceiptHandler(
        messageRepository: messageRepository, groupRepository: groupRepository,
        deferredReceipts: deferredReceipts)
    }
  }
  var incomingWhistleMessageHandler: IncomingWhistleMessageHandler {
    single {
      IncomingWhistleMessageHandler(
        whistleRepository: whistleRepository,
        deliveredReceiptHandler: incomingDeliveredReceiptHandler,
        incomingNotifier: app.incomingNotifier)
    }
  }
  var incomingAttachmentMessageHandler: IncomingAttachmentMessageHandler {
    single {
      IncomingAttachmentMessageHandler(
        messageRepository: messageRepository, groupRepository: groupRepository,
        incomingAttachments: incomingAttachmentRepository, transfers: app.transferManager,
        incomingNotifier: app.incomingNotifier, receipts: app.deliveredReceipts,
        pendingFrames: pendingGroupFrames)
    }
  }
  var incomingFetchStatusHandler: IncomingFetchStatusHandler {
    single {
      IncomingFetchStatusHandler(
        messageRepository: messageRepository, incomingAttachments: incomingAttachmentRepository)
    }
  }
  var controlFrameSender: ControlFrameSender {
    single {
      ControlFrameSender(messageRepository: messageRepository, groupRepository: groupRepository)
    }
  }
  var incomingControlFrameHandler: IncomingControlFrameHandler {
    single {
      IncomingControlFrameHandler(
        sender: controlFrameSender, repository: messageControlRepository,
        verification: contactVerificationRepository, deletion: messageDeletionRepository,
        messages: messageRepository, clock: app.systemClock, incomingNotifier: app.incomingNotifier,
        notificationsClearer: app.incomingNotifier,
        didRebind: IncomingDidRebindHandler(repository: didRebindRepository),
        groupCalls: groupCallRepository, ringKeys: groupRingKeys,
        devices: IncomingDevicesHandler(repository: deviceFramesRepository),
        spare: IncomingSpareHandler(repository: deviceFramesRepository),
        sync: IncomingSyncHandler(
          repository: syncApplier, links: linkFrameTaker,
          heard: { [unowned self] in await syncOutbox.linkPairHeard() }),
        pendingFrames: pendingGroupFrames)
    }
  }
  /// The ring keys of our group DIDs and of the members (`docs/protocols/group-calls.md`, "Ring
  /// wake"), and the watch that advertises a DID again when its ring changes.
  var groupRingKeys: GroupRingKeyRepository {
    single {
      GroupRingKeyRepository(
        store: groupRingKeyStore, groupMembers: groupMemberStore, mailboxes: mailboxStore,
        devices: deviceDirectory, outbox: { [unowned self] in controlOutboxRepository },
        sessionsReady: { [unowned self] in ratchetService.sessionReady },
        readvertise: { [unowned self] in try? await messageRepository.readvertiseOurDidIn($0) },
        clock: app.systemClock,
        isMailbox: { [unowned self] in await app.isOnMailbox($0) },
        isMaximum: { [level = app.maximumAnonymity] in level.isLevelKnown ? level.isOn : nil },
        levels: { [level = app.maximumAnonymity] in level.observe() })
    }
  }
  /// The group calls the groups announced; `incoming` feeds the in-app ring.
  var groupCallRepository: GroupCallRepositoryImpl {
    single {
      GroupCallRepositoryImpl(
        store: groupCallStore,
        isIn: { [unowned app] in await app.groupCallManager.isIn(callId: $0) },
        isInWithOthers: { [unowned app] in await app.groupCallManager.isWithOthers(callId: $0) },
        rootOf: { [deviceDirectory] in (try? await deviceDirectory.rootOf($0)) ?? $0 },
        countIn: { [unowned app] in await app.groupCallManager.peek($0).count },
        clock: app.systemClock)
    }
  }
  /// Deleting messages: the image cache, the export directory and the blob grants are the app's,
  /// reached when a removal first needs them.
  var messageDeletionRepository: MessageDeletionRepositoryImpl {
    single {
      let repository = MessageDeletionRepositoryImpl(
        messageStore: messageStore, attachmentStore: attachmentStore,
        conversationStore: conversationStore, groupMemberStore: groupMemberStore,
        outboxStore: messageControlOutboxStore, outgoingAttachments: outgoingAttachments,
        transaction: transaction, clock: app.systemClock, files: app.attachmentFileStore,
        imageCache: { [unowned app] in app.attachmentMemoryCache },
        exports: { [unowned app] in app.exportDirectory },
        navia: { [unowned app] in app.naviaManager },
        grants: { [unowned app] in app.blobControl },
        whistleLanes: { [unowned app] in app.whistleBlobLanes }, mailboxStore: mailboxStore,
        mailboxLinkUps: { [unowned app] in app.accountLinks.authentications() },
        waitsForOwnDid: { [unowned self] in
          try await transferStore.waitsForOwnDid(conversation: $0)
        },
        clearer: { [unowned app] in app.incomingNotifier })
      repository.setSyncRecorder(syncOutbox)
      return repository
    }
  }
  var forwardAttachmentRepository: ForwardAttachmentRepositoryImpl {
    single {
      ForwardAttachmentRepositoryImpl(
        messageStore: messageStore, conversationStore: conversationStore,
        attachmentStore: attachmentStore, transaction: transaction,
        files: app.attachmentFileStore, clock: app.systemClock)
    }
  }
  var deleteMessagesUseCase: DeleteMessagesUseCase {
    single {
      DeleteMessagesUseCase(
        repository: messageDeletionRepository, flush: flushControlOutboxUseCase)
    }
  }
  var messageControlRepository: MessageControlRepositoryImpl {
    single {
      MessageControlRepositoryImpl(
        messageStore: messageStore, conversationStore: conversationStore,
        groupPendingFrameStore: GroupPendingFrameStore(database: database),
        contactStore: contactStore, groupMemberStore: groupMemberStore,
        transaction: transaction, clock: app.systemClock)
    }
  }
  var controlWire: NaviaControlWire {
    single {
      NaviaControlWire(
        naviaManager: app.naviaManager, webSocketRepository: app.webSocketRepository,
        whistleWire: app.accountLinks, payFunding: pay.funder,
        onNeedsSubscription: { [paywall = app.paywallRequests] in paywall.request(.contact) },
        followers: { [unowned self] in peerFrameFollowers })
    }
  }
  private var groupStartRings: ControlOutboxRepositoryImpl.GroupStartRings {
    let ringer = GroupStartRinger(
      ports: GroupStartRinger.Ports(
        memberCount: { [groupMemberStore] in try? await groupMemberStore.getMemberCount(groupId: $0)
        },
        rootOf: { [deviceDirectory] in (try? await deviceDirectory.rootOf($0)) ?? $0 },
        isLive: { [groupCallStore] in (try? await groupCallStore.call(callId: $0))?.isLive == true
        },
        ringKey: { [groupRingKeyStore] in
          try? await groupRingKeyStore.key(groupId: $0, did: $1)
        },
        ring: { [unowned app] in await app.callSignaling.ringGroup($0, ttlS: $1) },
        laterCall: { [groupCallStore] groupId, callId, sinceMs in
          // Another device of ours may have started one just before
          ((try? await groupCallStore.live(groupId: groupId)) ?? [])
            .contains {
              $0.callId != callId && $0.startedAt >= sinceMs - GroupStartRinger.spreadMaxMs
            }
        },
        cancel: { [unowned app] in await app.callSignaling.cancelGroupRing($0) },
        nowMs: { [clock = app.systemClock] in clock.currentTimeMillis }))
    return ControlOutboxRepositoryImpl.GroupStartRings(
      started: { groupId, callId, ourRoot, recipient, queuedAt in
        Task {
          await withBackgroundTime(named: "nyx-group-ring") {
            await ringer.started(
              groupId: groupId, callId: callId, ourRoot: ourRoot, recipient: recipient,
              queuedAt: queuedAt)
          }
        }
      },
      ended: { [holdSession = app.holdSession] callId in
        // Before the call gives its own hold back: a cancel is packed with the session open
        holdSession(true)
        let cancelled = AsyncOneShot<Void>()
        Task {
          await withBackgroundTime(named: "nyx-group-ring") { await ringer.ended(callId) }
          cancelled.complete(())
        }
        // A cancel that waits for a connection goes on without the hold
        Task {
          _ = try? await withTimeoutOrNil(
            .milliseconds(GroupCallLimits.endHoldMs), clock: ContinuousClock()
          ) { try await cancelled.value() }
          holdSession(false)
        }
      })
  }
  var controlOutboxRepository: ControlOutboxRepositoryImpl {
    single {
      let repository = ControlOutboxRepositoryImpl(
        conversationStore: conversationStore, messageStore: messageStore,
        outboxStore: messageControlOutboxStore, groupMemberStore: groupMemberStore,
        accountStore: accountStore, chatDeletes: ChatDeleteOutboxStore(database: database),
        transaction: transaction, wire: controlWire, devices: deviceDirectory,
        isolated: syncRoutes, navia: { [unowned app] in app.naviaManager }, clock: app.systemClock)
      repository.setSyncRecorder(syncOutbox)
      repository.setGroupRingKeys(groupRingKeyStore)
      repository.setGroupStartRings(groupStartRings)
      return repository
    }
  }
  var messageReactionRepository: MessageReactionRepositoryImpl {
    single { MessageReactionRepositoryImpl(messageStore: messageStore) }
  }
  var observeReactionsUseCase: ObserveReactionsUseCase {
    single { ObserveReactionsUseCase(repository: messageReactionRepository) }
  }
  var reactToMessageUseCase: ReactToMessageUseCase {
    single {
      ReactToMessageUseCase(
        repository: controlOutboxRepository, flush: flushControlOutboxUseCase)
    }
  }
  var noteReminderRepository: NoteReminderRepositoryImpl {
    single { NoteReminderRepositoryImpl(messageStore: messageStore) }
  }
  var messagePinRepository: MessagePinRepositoryImpl {
    single { MessagePinRepositoryImpl(messageStore: messageStore) }
  }
  var observePinsUseCase: ObservePinsUseCase {
    single { ObservePinsUseCase(repository: messagePinRepository) }
  }
  var setMessagePinUseCase: SetMessagePinUseCase {
    single {
      SetMessagePinUseCase(repository: controlOutboxRepository, flush: flushControlOutboxUseCase)
    }
  }
  var editMessageUseCase: EditMessageUseCase {
    single {
      EditMessageUseCase(repository: controlOutboxRepository, flush: flushControlOutboxUseCase)
    }
  }
  var flushControlOutboxUseCase: FlushControlOutboxUseCase {
    single {
      FlushControlOutboxUseCase(repository: controlOutboxRepository, unlinks: linkPairUpkeep)
    }
  }
  var owePeerProfileUseCase: OwePeerProfileUseCase {
    single {
      OwePeerProfileUseCase(
        controlOutbox: controlOutboxRepository, flush: flushControlOutboxUseCase)
    }
  }
  var renameGroupUseCase: RenameGroupUseCase {
    single {
      RenameGroupUseCase(controlOutbox: controlOutboxRepository, flush: flushControlOutboxUseCase)
    }
  }
  var applyDefaultChatTimerUseCase: ApplyDefaultChatTimerUseCase {
    single {
      ApplyDefaultChatTimerUseCase(store: app.newChatTimerStore, setChatTimer: setChatTimerUseCase)
    }
  }
  var setChatTimerUseCase: SetChatTimerUseCase {
    single {
      SetChatTimerUseCase(
        repository: controlOutboxRepository, flush: flushControlOutboxUseCase)
    }
  }
  /// The lifetimes of messages: the expiry sweep and the view-once look. The image cache and the
  /// export directory are the app's, reached when a removal first needs them.
  var messageLifetimeRepository: MessageLifetimeRepositoryImpl {
    single {
      MessageLifetimeRepositoryImpl(
        messageStore: messageStore, attachmentStore: attachmentStore, transaction: transaction,
        control: messageControlRepository, clock: app.systemClock,
        files: app.attachmentFileStore,
        imageCache: { [unowned app] in app.attachmentMemoryCache },
        exports: { [unowned app] in app.exportDirectory },
        navia: { [unowned app] in app.naviaManager }, inFlight: sendsInFlight)
    }
  }
  /// The sends this session has running, which the message repository and the expiry sweep share.
  var sendsInFlight: SendsInFlight { single { SendsInFlight() } }
  var openViewOnceUseCase: OpenViewOnceUseCase {
    single { OpenViewOnceUseCase(lifetime: messageLifetimeRepository) }
  }
  var consumeViewOnceUseCase: ConsumeViewOnceUseCase {
    single { ConsumeViewOnceUseCase(lifetime: messageLifetimeRepository) }
  }
  var retryFailedMessagesUseCase: RetryFailedMessagesUseCase {
    single {
      RetryFailedMessagesUseCase(
        messageRepository: messageRepository,
        resendMessageUseCase: ResendMessageUseCase(messageRepository: messageRepository),
        webSocketRepository: app.webSocketRepository, transfers: app.transferManager,
        visibility: app.platform.visibility, isolated: syncRoutes)
    }
  }
  var retryPendingGroupFramesUseCase: RetryPendingGroupFramesUseCase {
    single {
      RetryPendingGroupFramesUseCase(
        groupRepository: groupRepository, webSocketRepository: app.webSocketRepository,
        catchUps: groupCatchUp)
    }
  }
  var resumeUnconfirmedInviteAcceptsUseCase: ResumeUnconfirmedInviteAcceptsUseCase {
    single {
      ResumeUnconfirmedInviteAcceptsUseCase(
        inviteRepository: inviteRepository, owePeerProfile: owePeerProfileUseCase)
    }
  }
  var readvertiseReceiveDidsUseCase: ReadvertiseReceiveDidsUseCase {
    single {
      ReadvertiseReceiveDidsUseCase(
        inviteRepository: inviteRepository,
        mediatorRoutingRepository: mediatorRoutingRepository,
        webSocketRepository: app.webSocketRepository,
        pushRegistration: app.pushRegistrar,
        mailboxRegistry: mailboxRepository,
        mainSocketDemandChanged: { [unowned app] in
          try? await app.webSocketInitializer.mainSocketDemandChanged()
        })
    }
  }
  /// The account delete: the mediator first, then this phone, which opens Welcome with no note.
  var deleteAccountUseCase: DeleteAccountUseCase {
    // Held by the handover itself, which a delete that stops waiting for it leaves running while
    // the phone is wiped
    let maximum = app.maximumAnonymity
    let directory = deviceDirectory
    let migrator = mailboxMigrator
    let navia = app.naviaManager
    let verdict: MailboxVerdict = { try await navia.mailboxVerdictIfOpen($0) }
    let handOver = HandOverGroupsUseCase(
      messages: messageRepository, groups: groupRepository, mailboxes: mailboxRepository,
      mailboxVerdict: verdict,
      isMaximum: { maximum.isOn },
      isMain: { (try? await directory.isMain()) ?? false },
      ownMoveEnds: { await migrator.ownMoveEnds(groupId: $0) })
    return DeleteAccountUseCase(
      inviteRepository: inviteRepository, mediatorRoutingRepository: mediatorRoutingRepository,
      mailboxRegistry: mailboxRepository, mailboxVerdict: verdict,
      channel: app.accountCloseChannel, handOver: handOver,
      otherDevices: accountDeleteSync,
      retire: { [retire = app.retireDevice()] in try await retire(notice: false) })
  }
  var mailboxRepository: MailboxRepositoryImpl {
    single {
      MailboxRepositoryImpl(
        store: mailboxStore, conversationStore: conversationStore,
        groupMemberStore: groupMemberStore, devices: deviceDirectory,
        messages: { [unowned self] in messageRepository })
    }
  }
  var receiveDidFactory: ReceiveDidFactoryImpl {
    single {
      ReceiveDidFactoryImpl(
        anonymity: app.maximumAnonymity, naviaRepository: app.naviaRepository,
        naviaManager: app.naviaManager, store: mailboxStore, channel: app.mailboxLinks,
        wakeKeys: app.wakeKeyRegistry, funding: PayMailboxFunding(funding: pay.funder))
    }
  }
  /// Ends the mailbox of a deleted chat or an expired invite.
  var mailboxCloser: MailboxCloser {
    single {
      MailboxCloser(
        store: mailboxStore, channel: app.mailboxLinks, funding: pay.funder,
        removeKeys: { [unowned self] did in try? await app.naviaManager.removeDidKeysIfOpen(did) })
    }
  }
  /// Closes the mailboxes that no chat, group or pending invite names, once each has been found
  /// so on two openings a day apart; their `mailbox-close` frames go out paced. A read that fails
  /// ends the pass with nothing closed. Run before the migrator makes a mailbox.
  func closeOrphanMailboxes() async {
    guard let own = try? await mailboxRepository.ownDids(),
      let chats = try? await mailboxRepository.directChatIds(),
      let invites = try? await inviteRepository.pendingInviteDidsOrThrow(),
      let devices = try? await deviceStore.thisDevices(),
      let pairs = try? await deviceStore.ownDevices()
    else { return }
    let owed = (try? await deviceStore.owedUnlinks()) ?? []
    // The DIDs this device and its link pairs use are mailboxes at Maximum, and are named too, a
    // removed device's among them until its `unlink` is taken
    let linked = Set(devices.map(\.deviceDid)).union(pairs.map(\.linkOurDid))
      .union(owed.map(\.linkOurDid))
    await mailboxCloser.collectOrphans(named: own.union(invites).union(linked), chatIds: chats)
  }
  var mailboxFlows: MailboxFlows {
    MailboxFlows(
      receiveDids: receiveDidFactory, anonymity: app.maximumAnonymity, wire: app.accountLinks)
  }
  var didRebindRepository: DidRebindRepositoryImpl {
    single {
      DidRebindRepositoryImpl(
        naviaRepository: app.naviaRepository, conversationStore: conversationStore,
        messageStore: messageStore, contactStore: contactStore,
        groupMemberStore: groupMemberStore, groupInviteStore: groupInviteStore,
        mediatorDidRepository: app.mediatorDidRepository, mediatorDID: app.mediatorDID,
        forgetMarks: { [unowned self] did in
          try? await PayStore(database: database).forgetFunded(did: did)
        },
        followDevices: { [unowned self] ours, old, new, list in
          try await deviceListIntake.applyRebound(
            ourDid: ours, oldRoot: old, newRoot: new, list: list)
        },
        groupMoves: { [unowned self] in mailboxMigrator },
        chatMoves: { [unowned self] in mailboxMigrator },
        readvertise: { [unowned self] did in app.mediatorAuthAdvertiser.advertiseLater(did) },
        backupOutdated: { [unowned self] in app.markBackupOutdated() },
        rosterLock: rosterLock,
        settleAdmin: { [unowned self] groupId in
          await groupRepository.settleAdmin(groupId: groupId)
        })
    }
  }
  /// The times the mailbox waits keep, in the preferences.
  var mailboxMoveTimes: MailboxMoveTimes {
    MailboxMoveTimes(
      due: { [unowned self] key in
        try app.securePreferences.getLong(key, defaultValue: 0)
      },
      keep: { [unowned self] key, at in try app.securePreferences.saveLong(key, at) })
  }

  /// The wait before the first write from a new mailbox of this linked device.
  var firstWriteWait: FirstWriteWait {
    single { FirstWriteWait(store: deviceStore, isolated: syncRoutes, clock: app.systemClock) }
  }

  /// What keeps a new mailbox apart from the link pair.
  var linkPairQuiet: LinkPairQuiet {
    single {
      LinkPairQuiet(
        pairs: { [unowned self] in
          var dids: [String] = []
          for device in (try? await deviceStore.ownDevices()) ?? []
          where (try? await mailboxStore.get(did: device.linkOurDid)) != nil {
            dids.append(device.linkOurDid)
          }
          return dids
        },
        lastUp: { [unowned self] did in
          (try? await mailboxStore.get(did: did))?.lastAuthAt ?? 0
        },
        hitPending: { [unowned self] did in
          let owners = (try? await mailboxRepository.wakeKeyOwners()) ?? []
          return app.wakeTagStore.pendingHits().contains { slot in
            guard let key = WakeSlot.key(of: slot, among: owners.map(\.wakeKey)) else {
              return false
            }
            return owners.contains { $0.wakeKey == key && $0.did == did }
          }
        },
        times: mailboxMoveTimes, anonymity: app.maximumAnonymity)
    }
  }

  /// When the sweep takes the link pair for an overdue key report.
  var linkReportSweep: LinkReportSweep {
    single {
      LinkReportSweep(
        overdue: { [unowned self] in await syncOutbox.overdueReport() }, times: mailboxMoveTimes)
    }
  }

  var mailboxMigrator: MailboxMigrator {
    single {
      let migrator = MailboxMigrator(
        anonymity: app.maximumAnonymity, store: mailboxStore,
        times: mailboxMoveTimes,
        conversationStore: conversationStore,
        receiveDids: receiveDidFactory, naviaRepository: app.naviaRepository,
        channel: app.mailboxLinks,
        hasSession: { [unowned self] ours, peer in
          (try? await ratchetService.hasSession(ourDid: ours, peerDid: peer)) ?? false
        },
        closeDid: { [unowned self] did in
          // The closing advertise: nothing receives on the old DID any more
          guard
            case .success? = try? await app.mediatorAuthAdvertiser.advertise(did, request: .changed)
          else { return false }
          return true
        },
        forgetMarks: { [unowned self] did in
          try? await PayStore(database: database).forgetFunded(did: did)
        },
        owesFrames: { [unowned self] did in
          // What still has to leave from the old DID needs it open
          (try? await MailboxStore(database: database).owesFrames(from: did)) != false
        },
        moveMarks: { [unowned self] peer, old, new in
          try? await PayStore(database: database).moveFunded(peer: peer, oldOwn: old, via: new)
        },
        openDid: { [unowned self] did in
          // The new DID of a move back is listed with the chat's attributes on the main socket
          // before the rebind goes out
          guard
            case .success? = try? await app.mediatorAuthAdvertiser.advertise(
              did, request: .listed(.conversation))
          else { return false }
          return true
        },
        fundDid: { [unowned self] did in
          // Its mark is funded once the mediator took a rebind, so a failed try spends no token
          _ = await pay.funder.fund(
            required: [], optional: [PayMark(did: did, kind: .in)], on: .main)
        },
        closeMailbox: { [unowned self] did in
          await mailboxCloser.closeMailbox(ourDid: did, peerDids: [])
        },
        removeKeys: { [unowned self] did in try? await app.naviaManager.removeDidKeysIfOpen(did) },
        inCall: { [unowned self] in
          if await app.isInGroupCall() { return true }
          return await app.callController.observeState().first { _ in true }?.isNonTerminal ?? false
        },
        oweResend: { [unowned self] ours, peer in
          try? await ratchetService.oweResend(ourDid: ours, peerDid: peer)
        },
        linkedDevices: { [unowned self] peer in
          (try? await deviceDirectory.peerDevices(peer)) ?? []
        },
        lists: ownDeviceLists,
        movesHeld: { [unowned self] in await relinkAtMaximum.holdsMoves() },
        linkPair: linkPairQuiet, firstWrites: firstWriteWait,
        devicesPending: { [unowned self] in (try? await deviceMinter.pending()) ?? 0 },
        mintDevice: { [unowned self] in _ = try? await deviceMinter.mintAll(limit: 1) },
        mintDevices: { [unowned self] in (try? await deviceMinter.mintAll()) ?? 0 },
        closeUnnamed: { [unowned self] in
          do {
            try await deviceMinter.closeUnnamed()
          } catch {
            NyxLog(.chat).warning("Unnamed mailboxes were not closed: \(errorTypeName(error))")
          }
        },
        isMain: { [unowned self] in (try? await deviceDirectory.isMain()) ?? false },
        backupOutdated: { [unowned self] in app.markBackupOutdated() },
        groupMemberStore: groupMemberStore, messageStore: messageStore,
        groupLeaveOutboxStore: GroupLeaveOutboxStore(database: database),
        transaction: transaction, rosterLock: rosterLock,
        settleAdmin: { [unowned self] groupId in
          await groupRepository.settleAdmin(groupId: groupId)
        },
        serviceEndpoint: { [unowned self] in app.mediatorOrigin.origin },
        mediatorDID: app.mediatorDID)
      ratchetService.setArrivalHandler { ours, peer in
        await migrator.onArrival(ourDid: ours, peerDid: peer)
      }
      return migrator
    }
  }
  var mainSocketWantedUseCase: MainSocketWantedUseCase {
    MainSocketWantedUseCase(
      inviteRepository: inviteRepository, mediatorRoutingRepository: mediatorRoutingRepository,
      mailboxRegistry: mailboxRepository, anonymity: app.maximumAnonymity,
      pushWithdrawalOwed: { [store = app.platform.pushStateStore] in
        store.read().pendingUnregister
      },
      isDraining: { [dial = app.dailyMainDial] in dial.isDraining })
  }
}

/// A level another device of the account told could not be taken over.
private struct PrivacyLevelNotTakenError: Error {}
