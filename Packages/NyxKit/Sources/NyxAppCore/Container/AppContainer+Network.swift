import Foundation
import NyxAttachments
import NyxData
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPay
import NyxPersistence
import NyxProtocol
import NyxPush
import NyxPushCore
import NyxTor
import NyxWake
import NyxWhistle

/// The route, Navia, the mediator socket, push and the organisation directory: the network
/// side of the object graph.
extension AppContainer {
  /// The mediator's `https` origin, which the directory, the blob URLs and the service endpoint of
  /// our DIDs read from the build's WebSocket URL; nil in a build with no mediator.
  var paymentNotices: any PaymentNotices {
    single { PreferencesPaymentNotices(preferences: autoDownloadPreferences) }
  }

  var mediatorOrigin: MediatorOriginConfig {
    platform.endpoint?.originConfig ?? MediatorOriginConfig(origin: nil)
  }
  var mediatorEndpointRepository: MediatorEndpointRepositoryImpl {
    single { MediatorEndpointRepositoryImpl(mediatorOrigin: mediatorOrigin) }
  }
  /// The mediator's DID: the build's, or the placeholder's of a build without one.
  var mediatorDID: String {
    (platform.endpoint ?? UnconfiguredMediatorConnecting.endpoint).mediatorDID
  }

  var naviaManager: NaviaManager {
    single {
      NaviaManager(keyGate: keyGate, mediatorOrigin: mediatorOrigin, ratchet: ratchetSealer)
    }
  }
  /// Turns the session's database passphrase into the pickle key of the Olm sessions, once per
  /// unlock.
  var ratchetCryptoProvider: SessionRatchetCryptoProvider {
    single { SessionRatchetCryptoProvider(keyGate: keyGate) }
  }
  /// The choke point's ratchet: it resolves the session's service at each call, so building the
  /// manager reads no database.
  var ratchetSealer: RatchetSealer {
    single {
      RatchetSealer(
        service: { [unowned self] in session().ratchetService },
        devices: { [unowned self] in session().deviceDirectory },
        firstWriteHeld: { [unowned self] did in await session().firstWriteWait.holds(did) },
        introductions: { [unowned self] in session().introductions })
    }
  }
  var naviaRepository: NaviaRepositoryImpl {
    single { NaviaRepositoryImpl(naviaManager: naviaManager) }
  }
  var mediatorDidRepository: MediatorDidRepositoryImpl {
    single {
      MediatorDidRepositoryImpl(read: { [unowned self] in
        try await session().accountStore.get()?.mediatorDid
      })
    }
  }

  // MARK: - The mediator socket

  /// The device epoch the connection AUTH carries when it is set. Nothing sets it before the
  /// restore and the transfer land, so no AUTH carries one.
  var deviceEpochRepository: DeviceEpochRepositoryImpl {
    single { DeviceEpochRepositoryImpl(preferences: securePreferences) }
  }
  /// How far the history restored from an archive reaches, the `have_until` of the ratchet's
  /// `init {restored}`: written by a restore, read by the peer directory.
  var restoredHistory: UserRestoredHistory {
    single { UserRestoredHistory(preferences: securePreferences) }
  }
  /// Whether the mediator closed the socket with 4001: the account moved to another phone.
  var accountSupersededRepository: AccountSupersededRepositoryImpl {
    single { AccountSupersededRepositoryImpl(preferences: securePreferences) }
  }

  /// The Tor transport of anonymous whistles. Building it starts nothing, creates no file and
  /// makes no native call: a whistle path, the directory or Advanced > Tor starts it.
  public var torController: TorController {
    single {
      TorController.live(
        applicationSupport: platform.applicationSupportDirectory, onionHosts: platform.onionHosts,
        memory: WakeBridgeMemory(wakeTagStore),
        levelChosen: { [store = mediatorRouteStore] in store.isLevelChosen })
    }
  }

  /// The bridge choice of Advanced > Tor, in the encrypted preferences.
  var torBridgeStore: TorBridgeStore {
    single {
      let wake = wakeTagStore
      return TorBridgeStore(
        preferences: autoDownloadPreferences, copy: { try wake.setBridges($0) },
        clearCopy: { try? wake.clearBridges() })
    }
  }

  /// The saved bridge choice, which every start of Tor reads fresh. A choice that cannot be read
  /// throws, so the start does nothing rather than going to the network without the bridge.
  var torBridges: @Sendable () async throws -> TorBridgeChoice {
    let store = torBridgeStore
    return { try store.current() }
  }

  /// What the Tor screen reads and asks of Tor: a new one for each opening of the screen, so each
  /// has a hold of its own.
  var torRepository: any TorRepository {
    TorRepositoryImpl(controller: torController, store: torBridgeStore)
  }

  /// The HTTP sessions over Tor, one isolation key each, which the whistle links dial through.
  var torHttp: TorHttp {
    single { TorHttp(ports: torController, onionHosts: platform.onionHosts) }
  }

  /// The app's visibility as the whistle links and the whistle transfers follow it.
  var whistleVisibility: ProcessLifecycleVisibility {
    single { ProcessLifecycleVisibility(lifecycle: platform.processLifecycle) }
  }

  /// The whistle and the mailbox links that waited for Tor together take their gaps in one line.
  var linkSpreadLine: SpreadLine { single { SpreadLine() } }

  /// The whistle links: every whistle's own WebSocket to the mediator's onion service. Building it
  /// starts nothing; the session's opening starts it (`WebSocketInitializer`). It is the data
  /// layer's `WhistleWire`, the screens' `WhistleTransport` and the session's `WhistleSession`.
  public var whistleLinks: WhistleLinks {
    single {
      WhistleLinks(
        tor: torController,
        bridges: torBridges,
        sockets: TorWhistleSocketFactory(torHttp: torHttp, onionHosts: platform.onionHosts),
        navia: naviaManager, deliveries: webSocketManager,
        visibility: whistleVisibility,
        whistles: { [unowned self] in session().whistleRepository },
        receipts: deliveredReceipts,
        mediatorDID: mediatorDID, spreadLine: linkSpreadLine)
    }
  }

  /// The mailbox links of the maximum anonymity mode: each mailbox's own WebSocket to the
  /// mediator's onion service, on its own Tor isolation key. Building it starts nothing.
  public var mailboxLinks: MailboxLinks {
    single {
      MailboxLinks(
        tor: torController,
        bridges: torBridges,
        sockets: TorWhistleSocketFactory(torHttp: torHttp, onionHosts: platform.onionHosts),
        navia: naviaManager, deliveries: webSocketManager,
        visibility: whistleVisibility,
        registry: { [unowned self] in session().mailboxRepository },
        receipts: deliveredReceipts,
        payFunding: { [unowned self] in session().pay.funder },
        mediatorDID: mediatorDID,
        maximum: { [anonymity = maximumAnonymity] in anonymity.isOn },
        spreadLine: linkSpreadLine, closedRefusal: leaveWhenClosed,
        closedDestination: { [unowned self] in await session().deviceDirectory.closed($0) })
    }
  }

  /// The data layer's `WhistleWire` and the session's `WhistleSession` over both kinds of link.
  public var accountLinks: AccountLinks {
    single { AccountLinks(whistles: whistleLinks, mailboxes: mailboxLinks) }
  }

  public var webSocketManager: WebSocketManager {
    single {
      let endpoint = platform.endpoint ?? UnconfiguredMediatorConnecting.endpoint
      let connecting: any WebSocketConnecting =
        platform.endpoint == nil
        ? UnconfiguredMediatorConnecting() : PinnedSession(gate: clearnetGate)
      return WebSocketManager(
        dialer: RoutedMediatorDialer(
          route: mediatorRouteStore,
          clearnet: ClearnetMediatorDialer(connecting: connecting, url: endpoint.webSocketURL),
          onion: OnionMediatorDialer(onion: mainOnionRoute, log: NyxLog(.whistles))),
        routeStore: mediatorRouteStore, powSolver: UniffiPowSolver(), endpoint: endpoint,
        packer: naviaManager, navia: naviaManager,
        readSocketDID: { [unowned self] in try await mediatorDidRepository.getOwnMediatorDid() },
        saveSocketDID: { [unowned self] in try await session().accountStore.setMediatorDid($0) },
        mediatorDidRepository: mediatorDidRepository,
        inboxJournal: { [unowned self] in
          SessionInboxJournal(recorder: { self.session().inboxJournalRecorder })
        },
        ackTracker: AckTracker(), controlCorrelator: controlCorrelator,
        lockDeadlineCheck: appLockObserver, keyGate: keyGate,
        isInForeground: { [unowned self] in webSocketLivenessMonitor.isInForeground },
        deviceEpoch: deviceEpochRepository, supersededState: accountSupersededRepository,
        buildNumber: Int64(Self.appVersionCode()),
        closedRefusal: leaveWhenClosed,
        closedDestination: { [unowned self] in await session().deviceDirectory.closed($0) },
        ratchet: SessionRatchetReceiving(service: { [unowned self] in session().ratchetService }),
        isBlockedPeer: { [unowned self] in
          try await session().conversationStore.isBlockedPeer($0)
        })
    }
  }
  var webSocketRepository: WebSocketRepositoryImpl {
    single { WebSocketRepositoryImpl(webSocketManager: webSocketManager) }
  }
  /// The gate of the actions that cannot work without the mediator.
  var requireConnection: RequireConnectionUseCase {
    RequireConnectionUseCase(webSocketRepository: webSocketRepository, anonymity: maximumAnonymity)
  }
  public var webSocketLivenessMonitor: WebSocketLivenessMonitor {
    single {
      WebSocketLivenessMonitor(
        manager: { [unowned self] in webSocketManager },
        authStateManager: authenticationStateManager, lifecycle: platform.livenessLifecycle)
    }
  }
  var controlCorrelator: ControlCorrelator { single { ControlCorrelator() } }
  var mediatorControlClient: MediatorControlClient {
    single {
      MediatorControlClient(
        correlator: controlCorrelator, writer: { [unowned self] in webSocketManager },
        packer: naviaManager, mediatorDidRepository: mediatorDidRepository,
        lockDeadlineCheck: appLockObserver, mediatorDID: mediatorDID)
    }
  }
  /// The `account-close` frames of the account delete, on the main socket.
  var accountCloseChannel: any AccountCloseChannel {
    MediatorAccountClose(
      controlClient: mediatorControlClient, socket: webSocketRepository,
      expect: { [unowned self] in webSocketManager.expectClose($0) },
      stopAdvertising: { [unowned self] in mediatorAuthAdvertiser.setStopped($0) })
  }
  var mediatorAuthAdvertiser: MediatorAuthAdvertiser {
    single {
      MediatorAuthAdvertiser(
        controlClient: mediatorControlClient, ringAuthority: naviaManager,
        attributes: { [unowned self] in
          SessionReceiveDidAttributes(reader: { self.session().receiveDidAttributesReader })
        },
        pushAllowed: { [unowned self] in mediatorRouteStore.knownPushAllowed },
        // A DID that cannot be told is kept off the main socket
        isMailbox: { [unowned self] in (try? await naviaManager.isMailboxDid($0)) ?? true },
        // A closed database leaves `did`: the read of its attributes meets it next and reports it
        speakingAs: { [unowned self] did in
          (try? await session().deviceDirectory.ourDeviceDid(did)) ?? did
        })
    }
  }

  /// The socket's start: Android's `WebSocketInitializer`, which `MainActivity` injects at every
  /// launch. The message handlers and the sweeps are the session's.
  public var webSocketInitializer: WebSocketInitializer {
    single {
      WebSocketInitializer(
        authStateManager: authenticationStateManager,
        connectWebSocketUseCase: ConnectWebSocketUseCase(webSocketRepository: webSocketRepository),
        disconnectWebSocketUseCase: DisconnectWebSocketUseCase(
          webSocketRepository: webSocketRepository, receipts: deliveredReceipts),
        webSocketRepository: webSocketRepository,
        incomingInvitationHandler: { [unowned self] in try session().incomingInvitationHandler },
        incomingChatMessageHandler: { [unowned self] in try session().incomingChatMessageHandler },
        incomingGroupMessageHandler: { [unowned self] in
          try session().incomingGroupMessageHandler
        },
        incomingWhistleMessageHandler: { [unowned self] in
          try session().incomingWhistleMessageHandler
        },
        incomingDeliveredReceiptHandler: { [unowned self] in
          try session().incomingDeliveredReceiptHandler
        },
        incomingAttachmentMessageHandler: { [unowned self] in
          try session().incomingAttachmentMessageHandler
        },
        incomingFetchStatusHandler: { [unowned self] in try session().incomingFetchStatusHandler },
        incomingControlFrameHandler: { [unowned self] in
          try session().incomingControlFrameHandler
        },
        retryFailedMessagesUseCase: { [unowned self] in try session().retryFailedMessagesUseCase },
        retryPendingGroupFramesUseCase: { [unowned self] in
          try session().retryPendingGroupFramesUseCase
        },
        flushControlOutboxUseCase: { [unowned self] in
          try session().flushControlOutboxUseCase
        },
        resumeUnconfirmedInviteAcceptsUseCase: { [unowned self] in
          try session().resumeUnconfirmedInviteAcceptsUseCase
        },
        readvertiseReceiveDidsUseCase: { [unowned self] in
          try session().readvertiseReceiveDidsUseCase
        },
        ratchetSessions: { [unowned self] in try session().ratchetSessions },
        syncPushRegistrationUseCase: { [unowned self] in
          SyncPushRegistrationUseCase(repository: pushRegistrar)
        },
        whistleSession: mailboxMaintenance,
        notificationPermissionPrompter: notificationPermissionRequester,
        issuePayTokens: { [unowned self] in
          // The pay pass may wait for hours for its turn, and what rings a phone does not need it
          session().groupRingKeys.start()
          await session().ringTokenSync.give()
          await session().pay.engine.sessionOpened()
        },
        mainSocketWanted: { [unowned self] in await session().mainSocketWantedUseCase() })
    }
  }

  // MARK: - Push and notifications

  var incomingNotifier: SystemIncomingNotifier {
    single {
      SystemIncomingNotifier(
        center: platform.notificationCenter, pushState: platform.pushStateStore,
        visibility: platform.visibility)
    }
  }
  public var notificationPermissionRequester: NotificationPermissionRequester {
    single {
      NotificationPermissionRequester(
        center: platform.notificationCenter, visibility: platform.visibility)
    }
  }
  var notificationAccessRepository: NotificationAccessRepositoryImpl {
    single {
      NotificationAccessRepositoryImpl(
        center: platform.notificationCenter, baseDirectory: platform.applicationSupportDirectory)
    }
  }
  var devicePushKeys: DevicePushKeys { single { DevicePushKeys(store: platform.pushKeyStore) } }
  /// The app's side of a push: a new token, as the extension's handler takes a wake.
  public var pushWakeHandler: PushWakeHandler {
    single { PushWakeHandler(store: platform.pushStateStore, keys: devicePushKeys) }
  }
  /// The APNs token's client: the app delegate hands it the token callbacks, and a token nobody
  /// waits for goes to `pushWakeHandler`.
  public var apnsTokenClient: APNsTokenClient {
    single {
      APNsTokenClient(
        registration: remoteNotificationRegistration,
        onNewToken: { [unowned self] in pushWakeHandler.onNewToken($0) })
    }
  }
  var pushRegistrar: PushRegistrar {
    single {
      PushRegistrar(
        control: MediatorPushControl(client: mediatorControlClient),
        store: platform.pushStateStore, keys: devicePushKeys,
        tokens: PushTokens(client: apnsTokenClient, store: platform.pushStateStore),
        wakeNotifier: incomingNotifier,
        pushAllowed: { [unowned self] in mediatorRouteStore.knownPushAllowed },
        withdrawn: { [unowned self] in try? await webSocketInitializer.mainSocketDemandChanged() })
    }
  }
  var requestNotificationPermission: RequestNotificationPermissionUseCase {
    single {
      RequestNotificationPermissionUseCase(
        accessRepository: notificationAccessRepository,
        pushAllowed: { [unowned self] in mediatorRouteStore.privacyLevel.pushAllowed },
        prompter: notificationPermissionRequester)
    }
  }

  // MARK: - The organisation directory

  /// What the directory, an organisation's entry and the logos are fetched through: Tor to the
  /// mediator's onion service, on the isolation key of the directory alone.
  var directoryTransport: TorDirectoryTransport {
    single {
      TorDirectoryTransport(
        torHttp: torHttp, onionHosts: platform.onionHosts, tor: torController, bridges: torBridges)
    }
  }

  var orgDirectoryRepository: OrgDirectoryRepositoryImpl {
    single {
      let origin = mediatorOrigin
      return OrgDirectoryRepositoryImpl(
        dataSource: OrgDirectoryDataSource(transport: directoryTransport, originConfig: origin),
        cache: OrgDirectoryCache(originConfig: origin), userPreferences: securePreferences,
        onFetched: { [orgLogoCache] in orgLogoCache.forgetMisses() })
    }
  }
}
