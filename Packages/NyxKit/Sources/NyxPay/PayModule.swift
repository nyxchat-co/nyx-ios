import Foundation
import NyxDomain
import NyxNetwork
import NyxOnion
import NyxPersistence
import NyxProtocol
import NyxTor

/// The payment tokens of the client, assembled: the wallet's engine, which asks the issuer for
/// batches, and the funder, which the send paths call on a `payment_required` NACK.
///
/// The issuer is shown every credential of the person in turn: the App Store's first, then the
/// activation code and family codes, so a lapsed purchase never hides a valid code.
public struct PayModule: Sendable {
  public let store: PayStore
  public let engine: PayEngine
  public let funder: PayFunder
  public let lapse: PayLapse
  public let subscription: PaySubscriptionService
  /// The codes of a family plan the person pays for.
  public let family: FamilySlots

  /// - Parameters:
  ///   - bridges: the person's saved Tor bridge choice, read at every request.
  ///   - origin: the mediator's HTTP origin, which serves the keys document.
  ///   - issuerURL: the issuer's own https origin (`PAY_ISSUER_URL` of the build), nil without one.
  public init(
    store: PayStore, preferences: any AutoDownloadPreferences, controlClient: MediatorControlClient,
    tor: TorController, torHttp: TorHttp, onionHosts: OnionHosts, pinnedSession: PinnedSession,
    gate: ClearnetGate, origin: MediatorOriginConfig, issuerURL: String?,
    bridges: @escaping @Sendable () throws -> TorBridgeChoice,
    billing: StoreKitBilling = StoreKitBilling(),
    mailboxRouting: PayMailboxRouting? = nil,
    mailboxRenewal: PayMailboxRenewal? = nil,
    mailboxSession: @escaping @Sendable () -> MediatorSession? = { nil },
    devices: any PayDevices = PayAlone(),
    tokensTaken: @escaping @Sendable () async -> Void = {},
    markInvites: @escaping @Sendable () -> Void = {}, chats: PayActiveChats
  ) {
    let nowMillis: @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    let sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    let issuerOrigin = PayIssuerOrigin.checked(issuerURL)
    let torFailures = issuerOrigin.map { _ in
      TorFailureMemory(preferences: preferences, gate: gate, nowMillis: nowMillis)
    }
    let transport = PayIssueTransport(routes: {
      // A choice that cannot be read starts no Tor: it is not read as "no bridge"
      let onion: [any PayRoute] =
        if (try? bridges()) != nil, let host = onionHosts.hosts.first {
          [
            TorPayRoute(
              tor: tor, torHttp: torHttp, choice: bridges, onionHost: host, memory: torFailures)
          ]
        } else { [] }
      return onion + [
        ClearnetPayRoute(
          session: pinnedSession.session, gate: gate, mediator: origin,
          issuerOrigin: issuerOrigin)
      ]
    })
    let keys = PayKeysProvider(
      store: PayKeysStore(preferences: preferences),
      fetch: { try await transport.keys().map { String(decoding: $0, as: UTF8.self) } },
      nowMillis: nowMillis)
    let lapse = PayLapse(preferences: preferences)
    let issuer = PayIssuer(
      store: store, keys: keys, blinding: NaviaPayBlinding(), transport: transport,
      sources: [
        StoreKitEntitlementSource(billing: billing), ActivationEntitlementSource(store: store),
      ],
      preferences: preferences, nowMillis: nowMillis)
    self.store = store
    self.lapse = lapse
    let session: @Sendable () -> MediatorSession? = {
      controlClient.connection?.session ?? mailboxSession()
    }
    let funder = PayFunder(
      store: store, client: PayFundClient(controlClient: controlClient),
      routing: mailboxRouting,
      currentEpoch: {
        session()?.payWindow(now: nowMillis())?.epoch ?? PayEpoch(unixMillis: nowMillis())
      },
      hold: PayMarkHold(preferences: preferences, nowMillis: nowMillis))
    self.funder = funder
    engine = PayEngine(
      store: store, issuer: issuer,
      session: session, lapse: lapse,
      funder: funder, preferences: preferences, nowMillis: nowMillis, sleep: sleep,
      renewal: mailboxRenewal, devices: devices, tokensTaken: tokensTaken,
      markInvites: markInvites, chats: { try await chats.since($0) })
    let family = FamilySlots(
      store: store, transport: transport, familyCredential: { await billing.familyCredential() },
      preferences: preferences)
    self.family = family
    subscription = PaySubscriptionService(
      billing: billing, store: store, engine: engine, keys: keys,
      paidThrough: PayPaidThrough(preferences: preferences), family: family, nowMillis: nowMillis)
  }
}
