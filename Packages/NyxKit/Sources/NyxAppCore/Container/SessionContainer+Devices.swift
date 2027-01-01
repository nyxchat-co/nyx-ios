import Foundation
import NyxData
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPersistence
import NyxProtocol
import UIKit

/// The linked devices of the account: what nyx-android's `LinkModule` provides.
extension SessionContainer {
  var ownRoots: OwnRoots {
    single { OwnRoots(conversations: conversationStore, groupMembers: groupMemberStore) }
  }

  var linkEnvironment: AccountLinkEnvironment {
    single {
      AccountLinkEnvironment(
        level: { [unowned app] in app.mediatorRouteRepository.privacyLevel },
        subscribed: { [unowned self] in
          let status = await app.subscription.status()
          return !(status.enforced && status.tier != .active)
        },
        deviceName: { UIDevice.current.name })
    }
  }

  var linkTransport: NaviaLinkTransport {
    single {
      NaviaLinkTransport(
        navia: app.naviaRepository, origin: app.mediatorOrigin, mediatorDID: app.mediatorDID,
        advertiser: app.mediatorAuthAdvertiser, keyDirectory: inviteKeyDirectory,
        wire: controlWire, account: accountStore, socket: app.webSocketRepository,
        ratchet: { [unowned self] in ratchetService }, receiveDids: receiveDidFactory,
        anonymity: app.maximumAnonymity, mailboxes: mailboxStore, closer: mailboxCloser)
    }
  }

  var deviceMinter: DeviceMinter {
    single {
      DeviceMinter(
        roots: ownRoots, transport: linkTransport, store: deviceStore, outbox: syncOutbox,
        directory: deviceDirectory, closer: app.closer, anonymity: app.maximumAnonymity,
        levelChosen: { [unowned self] in app.mediatorRouteStore.isLevelChosen },
        isMailbox: { [unowned self] did in try await mailboxStore.get(did: did) != nil })
    }
  }

  /// Which chat of this linked device cannot be written in yet.
  var chatSetups: ChatSetups {
    single {
      ChatSetups(
        store: deviceStore, anonymity: app.maximumAnonymity,
        isMailbox: { [unowned self] did in
          // A row says it is one with Navia still opening; without one only an open Navia can tell
          if (try? await mailboxStore.get(did: did)) != nil { return true }
          return try? await app.accountLinks.carries(did)
        },
        session: app.authenticationStateManager,
        asking: { [unowned self] in
          ChatSetups.Asking(minter: deviceMinter, waits: firstWriteWait)
        },
        clock: app.systemClock,
        mayCall: { [unowned self] in await linkedCallRule.allows($0) })
    }
  }

  /// Which DID of this device anything of a call may be written from.
  var linkedCallRule: LinkedCallRule {
    single {
      LinkedCallRule(
        directory: deviceDirectory, store: deviceStore,
        isMaximum: { [unowned app] in app.maximumAnonymity.isOn },
        isMailbox: { [naviaManager = app.naviaManager] in
          try await naviaManager.isMailboxDid($0)
        })
    }
  }

  var ownDeviceLists: OwnDeviceLists {
    single {
      OwnDeviceLists(
        store: deviceStore, roots: ownRoots, signer: NaviaListSigner(navia: app.naviaManager),
        outbox: syncOutbox,
        oweList: { [unowned self] conversationId, recipient, list, removal in
          try await controlOutboxRepository.oweDevices(
            conversationId: conversationId, recipient: recipient, body: list, removal: removal)
        },
        spares: { [unowned self] root, peer in
          guard let ik = try await ratchetService.pinnedKey(ourDid: root, peerDid: peer),
            let spare = try await deviceDirectory.takeSpare(ourDid: root, peerDid: peer),
            let otk = Base64Url.decode(spare.otk), let kem = Base64Url.decode(spare.kem)
          else { return nil }
          return SpareHandOver(
            root: root, peer: peer, ik: ik,
            spare: SpareBundle(otk: otk, kem: kem, caps: UInt8(truncatingIfNeeded: spare.caps)))
        },
        usedLocally: { [unowned self] did in
          try await !conversationStore.findAnyConversationCandidates(did).isEmpty
        },
        forgetDevice: { [unowned self] did in try await ratchetService.forgetDevice(did) },
        isMailbox: { [unowned self] did in try await mailboxStore.get(did: did) != nil },
        isMaximum: { [unowned self] in app.maximumAnonymity.isOn },
        transaction: transaction,
        rings: ringTokenSync, closings: deviceClosings, clock: app.systemClock)
    }
  }

  /// The devices linked below Maximum: which the person is asked about, and what is done with a yes.
  var relinkAtMaximum: RelinkAtMaximum {
    single {
      RelinkAtMaximum(
        store: deviceStore, directory: deviceDirectory, routes: app.mediatorRouteRepository,
        isMailbox: { [unowned self] did in try await mailboxStore.get(did: did) != nil },
        unlink: { [unowned self] id in await unlinkDeviceUseCase(id) })
    }
  }

  var callerListRelease: CallerListRelease {
    single {
      CallerListRelease(
        directory: deviceDirectory, outbox: messageControlOutboxStore,
        maximum: { [unowned self] in await syncRoutes.perConversation() },
        release: { [unowned self] conversationId, recipient in
          await releaseDeviceList(conversationId: conversationId, recipient: recipient)
        })
    }
  }

  /// Sends the `devices` row owed to `recipient` at once, below Maximum: there a frame sent to one
  /// chat alone, or to every chat at once, would tie the mailboxes together in time, so the row
  /// waits for a frame of its chat.
  ///
  /// - Returns: whether it left.
  @discardableResult
  func releaseDeviceList(conversationId: String, recipient: String) async -> Bool {
    if await syncRoutes.perConversation() { return false }
    return await controlOutboxRepository.releaseDevices(
      conversationId: conversationId, recipient: recipient)
  }

  var snapshotSender: SnapshotSender {
    single {
      SnapshotSender(
        archive: app.backupArchiveImpl, contacts: app.backupArchiveImpl, outbox: syncOutbox)
    }
  }

  var linkDeviceUseCase: LinkDeviceUseCase {
    single {
      LinkDeviceUseCase(
        env: linkEnvironment, transport: linkTransport, store: deviceStore,
        directory: deviceDirectory, snapshots: snapshotSender, outbox: syncOutbox, roots: ownRoots,
        unlink: unlinkDeviceUseCase,
        pending: PreferencePendingLink(preferences: app.securePreferences),
        isolated: syncRoutes)
    }
  }

  var unlinkDeviceUseCase: UnlinkDeviceUseCase {
    single {
      UnlinkDeviceUseCase(
        store: deviceStore, directory: deviceDirectory, lists: ownDeviceLists, outbox: syncOutbox,
        transport: linkTransport, closes: owedCloses, unlinks: owedUnlinks,
        transaction: transaction,
        flush: { [unowned self] in _ = try? await controlOutboxRepository.flush() })
    }
  }

  var closingStore: ClosingStore {
    single { ClosingStore(database: database) }
  }

  /// The closings linked devices signed, which the main device keeps and asks for.
  var deviceClosings: DeviceClosings {
    single {
      DeviceClosings(
        devices: deviceStore, closings: closingStore, closer: app.closer,
        accountDid: { [unowned self] in try await accountStore.get()?.mediatorDid },
        outbox: { [unowned self] in syncOutbox }, clock: app.systemClock)
    }
  }

  var owedCloses: OwedCloses {
    single {
      OwedCloses(
        closings: closingStore,
        wire: MediatorDidCloser(
          main: { [control = app.mediatorControlClient] type, requires, members, timeout in
            try await control.request(type, requires: requires, members: members, timeout: timeout)
          },
          mailbox: { [unowned app] did in
            { type, requires, members, timeout in
              try await app.mailboxLinks.request(
                whistleDid: did, type: type, requires: requires, members: members, id: nil,
                timeout: timeout
              ).result
            }
          }),
        isMailbox: { [unowned self] did in try await mailboxStore.get(did: did) != nil },
        isClosed: { [unowned self] did in try await mailboxStore.isOver(did: did) },
        maximum: { [anonymity = app.maximumAnonymity] in anonymity.isOn },
        ask: { [unowned self] in try await deviceClosings.ask() }, clock: app.systemClock)
    }
  }

  var owedUnlinks: OwedUnlinks {
    single { OwedUnlinks(store: deviceStore, transport: linkTransport, isolated: syncRoutes) }
  }

  var linkPairUpkeep: LinkPairUpkeep {
    single {
      LinkPairUpkeep(
        owed: owedUnlinks, link: { [unowned self] in linkDeviceUseCase }, closes: owedCloses)
    }
  }

  var linkedDevices: LinkedDevicesServiceImpl {
    single {
      LinkedDevicesServiceImpl(
        link: linkDeviceUseCase, unlink: unlinkDeviceUseCase,
        declare: DeclareLostUseCase(
          store: deviceStore, directory: deviceDirectory, closes: owedCloses,
          flush: { [unowned self] in _ = try? await controlOutboxRepository.flush() }),
        store: deviceStore, directory: deviceDirectory,
        maximum: { [anonymity = app.maximumAnonymity] in anonymity.isOn })
    }
  }

  var joinProgress: JoinProgress {
    single {
      let underWay: Bool
      do {
        let stage = try app.joinMarker.stage()
        underWay = stage == .paired || stage == .filed
      } catch {
        // Unread is under way: nothing that waits for the end of a join starts over one
        underWay = true
      }
      return JoinProgress(workHold: app.backupWorkHold, startsOver: underWay)
    }
  }

  var joinConfirmation: JoinConfirmation {
    single {
      JoinConfirmation(
        env: linkEnvironment, store: deviceStore, roots: ownRoots, minter: deviceMinter,
        outbox: syncOutbox)
    }
  }

  private var unfinishedJoin: UnfinishedJoin {
    let users = app.userRepository
    return UnfinishedJoin(
      store: deviceStore, transport: linkTransport, outbox: syncOutbox, owed: owedUnlinks,
      roots: ownRoots, marker: app.joinMarker, confirmation: joinConfirmation,
      recovery: app.backupArchiveImpl.recovery,
      isSetupComplete: { try await users.isSetupComplete() },
      leaver: { [unowned self] in accountLeaver })
  }

  var joinAccount: JoinAccountUseCase {
    single {
      JoinAccountUseCase(
        env: linkEnvironment, transport: linkTransport, store: deviceStore,
        archive: app.backupArchiveImpl,
        minter: deviceMinter,
        signer: NaviaListSigner(navia: app.naviaManager),
        ratchet: { [unowned self] in ratchetService }, progress: joinProgress,
        rootMover: LinkedRootMove(
          store: deviceStore, conversations: conversationStore, messages: messageStore,
          groupMembers: groupMemberStore, transaction: transaction, rosterLock: rosterLock,
          settleAdmin: { [unowned self] groupId in
            await groupRepository.settleAdmin(groupId: groupId)
          }),
        marker: app.joinMarker, confirmation: joinConfirmation, unfinished: unfinishedJoin,
        firstWrites: firstWriteWait)
    }
  }

  /// Whether a contact can know this linked device yet, and the ask that makes it so.
  var introductions: Introductions {
    single {
      Introductions(
        directory: deviceDirectory, requests: { [unowned self] in rootRequests },
        atMaximum: { [unowned self] in
          if app.maximumAnonymity.isOn { return true }
          return try await deviceStore.mainLevel()
            == PrivacyLevel.allCases.firstIndex(of: .maximum)
        },
        heard: { [unowned self] ours, peer in
          try await ratchetStore.heardFrom(ourDid: ours, peerDid: peer)
        },
        chatOf: { [unowned self] ours, peer in
          try await ratchetPeerDirectory.conversationOf(ourDid: ours, peerDid: peer)
        },
        changed: { [unowned self] conversationId in
          try await messageStore.touchSending(conversationId: conversationId)
        },
        offMain: { [unowned self] ourDid in
          if await app.isOnMailbox(ourDid) { return true }
          guard let root = try? await deviceDirectory.rootOf(ourDid) else { return true }
          if root.utf8.elementsEqual(ourDid.utf8) { return false }
          return await app.isOnMailbox(root)
        })
    }
  }

  var rootRequests: RootRequests {
    single {
      RootRequests(
        store: deviceStore, directory: deviceDirectory, outbox: syncOutbox,
        ops: AccountRootOps(
          invites: inviteRepository, users: app.userRepository,
          createGroup: CreateGroupUseCase(
            groupRepository: groupRepository, requireConnection: app.requireConnection,
            defaultTimer: applyDefaultChatTimerUseCase),
          sendInvite: SendGroupInviteUseCase(
            groupRepository: groupRepository, requireConnection: app.requireConnection),
          acceptInvite: AcceptGroupInviteUseCase(
            groupRepository: groupRepository, userRepository: app.userRepository,
            requireConnection: app.requireConnection),
          messages: messageRepository, requestWithCode: requestWithCode,
          requestWithScan: requestWithScan, historyServer: historyServer, spread: spreadChats,
          releaseLists: { [unowned self] conversationId in
            try await controlOutboxRepository.releaseDevices(conversationId: conversationId)
          },
          ourGroupDid: { [unowned self] id in
            try await groupMemberStore.getOurGroupDid(groupId: id)
          },
          isOnMailbox: { [unowned self] in await app.isOnMailbox($0) }),
        anonymity: app.maximumAnonymity,
        arrival: app.historyArrival,
        announced: { [unowned self] conversationId, result in
          await introductions.announced(conversationId, result: result)
        })
    }
  }

  /// A contact's one-time word code taken without a screen, for a linked device that entered it.
  var requestWithCode: RequestWithCodeUseCase {
    single {
      RequestWithCodeUseCase(
        wordCode: WordCode(words: Bip39Wordlist.english),
        endpoint: GetMediatorServiceEndpointUseCase(
          mediatorEndpointRepository: app.mediatorEndpointRepository),
        generateDid: GeneratePairwiseDidUseCase(naviaRepository: app.naviaRepository),
        mediatorDid: app.mediatorDID,
        sendAuth: SendAuthMessageUseCase(inviteRepository: inviteRepository),
        take: TakeInviteCodeUseCase(inviteRepository: inviteRepository),
        createConversation: CreateConversationUseCase(messageRepository: messageRepository),
        deleteConversation: { [unowned self] id in
          let delete = DeleteConversationUseCase(
            messageRepository: messageRepository, groupRepository: groupRepository,
            whistleRepository: whistleRepository, messageDeletion: messageDeletionRepository,
            flush: flushControlOutboxUseCase, setups: chatSetups)
          _ = try? await delete(id)
        },
        sendInvite: SendInviteMessageUseCase(
          inviteRepository: inviteRepository, newContactRings: newContactHooks))
    }
  }

  /// The invite QR code a linked device scanned, taken without a screen.
  var requestWithScan: RequestWithScanUseCase {
    single {
      RequestWithScanUseCase(
        validate: ValidateConnectionCodeUseCase(qrScanRepository: app.qrScanRepository),
        endpoint: GetMediatorServiceEndpointUseCase(
          mediatorEndpointRepository: app.mediatorEndpointRepository),
        generateDid: GeneratePairwiseDidUseCase(naviaRepository: app.naviaRepository),
        mediatorDid: app.mediatorDID,
        sendAuth: SendAuthMessageUseCase(inviteRepository: inviteRepository),
        recognise: RecogniseCodeUseCase(
          verification: contactVerificationRepository, inviteRepository: inviteRepository),
        prepareVerification: PrepareScanVerificationUseCase(
          verification: contactVerificationRepository),
        take: TakeInviteCodeUseCase(inviteRepository: inviteRepository),
        createConversation: CreateConversationUseCase(messageRepository: messageRepository),
        deleteConversation: { [unowned self] id in
          let delete = DeleteConversationUseCase(
            messageRepository: messageRepository, groupRepository: groupRepository,
            whistleRepository: whistleRepository, messageDeletion: messageDeletionRepository,
            flush: flushControlOutboxUseCase, setups: chatSetups)
          _ = try? await delete(id)
        },
        sendInvite: SendInviteMessageUseCase(
          inviteRepository: inviteRepository, newContactRings: newContactHooks))
    }
  }

  /// The main device's side of the history transfer to a linked device.
  var historyServer: HistoryServer {
    single {
      HistoryServer(
        sessions: app.transferSessions, archive: app.backupArchiveImpl, directory: deviceDirectory)
    }
  }

  /// The linked device's side: asks the main device for the history, over the LAN.
  var fetchHistory: FetchHistoryUseCase {
    single {
      FetchHistoryUseCase(
        requests: rootRequests, sessions: app.transferSessions, archive: app.backupArchiveImpl,
        arrival: app.historyArrival,
        applyParked: { [unowned self] in try await messageControlRepository.applyParked() },
        workHold: app.backupWorkHold)
    }
  }

  /// What this graph keeps in memory of the account, forgotten at the erase: the graph lives on and
  /// serves the next one. Only what was built keeps anything, and nothing is built for this.
  func forgetErasedAccount() async {
    if singles.isBuilt("joinAccount") { await joinAccount.forget() }
    if singles.isBuilt("linkDeviceUseCase") { await linkDeviceUseCase.forget() }
    if singles.isBuilt("fetchHistory") { await fetchHistory.forget() }
    if singles.isBuilt("chatSetups") { chatSetups.forget() }
    if singles.isBuilt("rootRequests") { await rootRequests.forgetAll() }
    if singles.isBuilt("introductions") { introductions.forget() }
    if singles.isBuilt("syncOutbox") { syncOutbox.forgetAll() }
    if singles.isBuilt("mailboxMigrator") { await mailboxMigrator.forgetMintWait() }
    app.owedHistory.setAwaited(false)
  }

  /// Whether this is a linked device whose join is complete and whose history is still owed.
  func owesHistory() async throws -> Bool {
    guard try app.historyArrival.isOwed(), try await app.userRepository.isSetupComplete()
    else { return false }
    return try await deviceStore.ownDevices().contains { $0.main && !$0.linkPeerDid.isEmpty }
  }

  /// How a linked device hands a typed word code to the main device.
  var codeRelay: MainDeviceCodeRelay {
    single {
      MainDeviceCodeRelay(requests: rootRequests, directory: deviceDirectory)
    }
  }

  var linkedClosings: LinkedClosings {
    single {
      LinkedClosings(
        store: deviceStore, queue: syncStore,
        accountDid: { [unowned self] in try await accountStore.get()?.mediatorDid },
        closer: app.closer, outbox: syncOutbox)
    }
  }

  var linkSyncItems: LinkSyncItems {
    single {
      LinkSyncItems(
        join: { [unowned self] in joinAccount }, lists: { [unowned self] in ownDeviceLists },
        requests: rootRequests,
        tokens: DeviceGifts(
          store: deviceStore, takeTokens: { [unowned self] in try await pay.engine.take($0) }),
        leaver: accountLeaver,
        closings: { [unowned self] in linkedClosings },
        held: { [unowned self] in deviceClosings },
        deviceListed: { [unowned self] in
          await ringTokenSync.give()
          await pay.engine.giveToDevices()
        },
        deviceReady: { [unowned self] in await linkDeviceUseCase.deviceReady($0) },
        left: { [unowned self] in
          await linkDeviceUseCase.left(deviceId: $0)
          await unlinkDeviceUseCase.left(ownDeviceId: $0)
        },
        contacts: app.backupArchiveImpl,
        // The new chats get a DID of this device each, as the chats of the snapshot did
        contactsFiled: { [unowned self] in await joinAccount.mintNew() })
    }
  }

  /// How a linked device closes its accounts and wipes when it leaves the account.
  var accountLeaver: LeaveAccount {
    single {
      LeaveAccount(
        delete: { [unowned self] in await deleteAccountUseCase() },
        eraseOnly: { [retire = app.retireDevice()] in try await retire(notice: false) },
        note: { [notice = app.erasedNoticeStore] in notice.mark($0) })
    }
  }

  /// What a linked device asks of the person when the main device's identity key changed.
  var mainReplacement: MainReplacement {
    single { MainReplacement(store: deviceStore, leaver: accountLeaver) }
  }

  var accountLevelCatchUp: AccountLevelCatchUp {
    single {
      AccountLevelCatchUp(
        devices: deviceStore,
        level: { [unowned app] in app.mediatorRouteRepository.privacyLevel },
        takeOver: { [unowned app] in await app.setPrivacyLevel.takeOver($0) },
        tell: { [unowned app] in await app.setPrivacyLevel.tellInForce() },
        finishRelink: { [unowned app] in await app.setPrivacyLevel.finishRelink() })
    }
  }

  /// The ring tokens the main device gives its linked devices.
  var ringTokenSync: RingTokenSync {
    single {
      RingTokenSync(
        store: deviceStore, directory: deviceDirectory, roots: ownRoots, outbox: syncOutbox,
        level: { [unowned app] in
          app.mediatorRouteRepository.isLevelKnown
            ? app.mediatorRouteRepository.privacyLevel.backupName : nil
        },
        isMailbox: { [unowned self] did in try await mailboxStore.get(did: did) != nil },
        derive: { [naviaManager = app.naviaManager] ours, callee in
          try await naviaManager.ringToken(ownDid: ours, peerDid: callee)
        })
    }
  }

  /// A chat made after linking, told to the linked devices.
  var contactSync: ContactSync {
    single {
      ContactSync(
        store: deviceStore, directory: deviceDirectory, source: app.backupArchiveImpl,
        roots: ownRoots, outbox: syncOutbox,
        isMailbox: { [unowned self] did in try await mailboxStore.get(did: did) != nil })
    }
  }

  /// What is told of a direct chat that has just become active and of a group we created or joined.
  var newContactHooks: NewContactHooks {
    single { NewContactHooks([ringTokenSync, contactSync]) }
  }

  var linkFrameTaker: LinkFrameTaker {
    single {
      LinkFrameTaker(
        join: { [unowned self] in joinAccount }, link: { [unowned self] in linkDeviceUseCase })
    }
  }

  var accountDeleteSync: AccountDeleteSync {
    single { AccountDeleteSync(store: deviceStore, directory: deviceDirectory, outbox: syncOutbox) }
  }
}

extension AppContainer {
  /// What a linked device asks of the person when its main device's identity key changed.
  public var mainReplacement: MainReplacement { session().mainReplacement }
}
